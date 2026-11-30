/* wasm3_host — 把多份 wasm 放进同一个 wasm3 运行时。
 *
 * 第一份必须是 C 运行库，注册名为 env：它导出 memory、函数表和运行时函数。
 * 后面每一份是一个业务库。它们的 import 已经改成定义该符号的模块名。
 * 所有模块共用这一块内存，因此 GC、字符串池、pin 栈和异常帧只有一份，
 * 都落在运行库的数据里。各模块仍有自己的代码、常量和线性栈。
 * setjmp/longjmp 是宿主函数：续接点在解释器里，帧链仍在共享内存里。
 *
 * 用法: wasm3_host <runtime.wasm> <biz.wasm>...
 * 入口是最后一个导出 __original_main 或 main 的模块。
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <time.h>

#include "wasm3.h"

#define HOST_STACK_SLOTS (512 * 1024)
#define MAX_WASM_SIZE (256 * 1024 * 1024)
#define MAX_MODULES 64

static int g_exit_code;
static int g_did_exit;

static int fail(const char* what, M3Result err) {
    fprintf(stderr, "wasm3_host: %s: %s\n", what, err ? err : "failed");
    return 1;
}

static unsigned char* read_file(const char* path, uint32_t* out_size) {
    FILE* f = fopen(path, "rb");
    if (!f) {
        fprintf(stderr, "wasm3_host: cannot open %s\n", path);
        return NULL;
    }
    if (fseek(f, 0, SEEK_END) != 0) {
        fclose(f);
        return NULL;
    }
    long size = ftell(f);
    if (size < 8 || size > MAX_WASM_SIZE) {
        fprintf(stderr, "wasm3_host: invalid wasm size %ld (%s)\n", size, path);
        fclose(f);
        return NULL;
    }
    if (fseek(f, 0, SEEK_SET) != 0) {
        fclose(f);
        return NULL;
    }
    unsigned char* buf = (unsigned char*)malloc((size_t)size);
    if (!buf || fread(buf, 1, (size_t)size, f) != (size_t)size) {
        fprintf(stderr, "wasm3_host: read failed: %s\n", path);
        free(buf);
        fclose(f);
        return NULL;
    }
    fclose(f);
    *out_size = (uint32_t)size;
    return buf;
}

static const char* module_name_of(const char* path) {
    const char* base = path;
    for (const char* p = path; *p; p++) {
        if (*p == '/') base = p + 1;
    }
    return base;
}

m3ApiRawFunction(host_write) {
    m3ApiGetArg(int32_t, stream);
    m3ApiGetArg(int32_t, ptr);
    m3ApiGetArg(int32_t, len);
    if (len < 0) m3ApiTrap(m3Err_trapOutOfBoundsMemoryAccess);
    const char* bytes = (const char*)m3ApiOffsetToPtr(ptr);
    m3ApiCheckMem(bytes, (size_t)len);
    FILE* out = stream == 2 ? stderr : stdout;
    if (len > 0) fwrite(bytes, 1, (size_t)len, out);
    if (stream != 2) fflush(out);
    m3ApiSuccess();
}

m3ApiRawFunction(host_time_us) {
    m3ApiReturnType(int64_t);
    struct timespec ts;
    int64_t us = 0;
    if (timespec_get(&ts, TIME_UTC) == TIME_UTC) {
        us = (int64_t)ts.tv_sec * 1000000 + ts.tv_nsec / 1000;
    }
    m3ApiReturn(us);
}

m3ApiRawFunction(host_exit) {
    m3ApiGetArg(int32_t, code);
    g_exit_code = code;
    g_did_exit = 1;
    m3ApiTrap(m3Err_trapExit);
}

m3ApiRawFunction(host_setjmp) {
    m3ApiReturnType(int32_t);
    m3ApiGetArgMem(uint8_t*, buf);
    m3ApiCheckMem(buf, 16);
    if (!m3_D2CSetjmp(runtime, buf, raw_return)) m3ApiTrap("d2c setjmp");
    m3ApiReturn(0);
}

m3ApiRawFunction(host_longjmp) {
    m3ApiGetArgMem(uint8_t*, buf);
    m3ApiGetArg(int32_t, val);
    m3ApiCheckMem(buf, 16);
    if (!m3_D2CLongjmp(runtime, buf, val)) m3ApiTrap("d2c longjmp");
    m3ApiTrap("d2c longjmp");
}

static M3Result link_host(IM3Module module) {
    M3Result result;
    result = m3_LinkRawFunction(module, "host", "write", "v(iii)", &host_write);
    if (result && result != m3Err_functionLookupFailed) return result;
    result = m3_LinkRawFunction(module, "host", "time_us", "I()", &host_time_us);
    if (result && result != m3Err_functionLookupFailed) return result;
    result = m3_LinkRawFunction(module, "host", "exit", "v(i)", &host_exit);
    if (result && result != m3Err_functionLookupFailed) return result;
    result = m3_LinkRawFunction(module, "host", "setjmp", "i(i)", &host_setjmp);
    if (result && result != m3Err_functionLookupFailed) return result;
    result = m3_LinkRawFunction(module, "host", "longjmp", "v(ii)", &host_longjmp);
    if (result && result != m3Err_functionLookupFailed) return result;
    return m3Err_none;
}

static M3Result call_if_present(IM3Module module, const char* name) {
    IM3Function fn = NULL;
    M3Result result = m3_FindFunctionIn(&fn, module, name);
    if (result) return m3Err_none;
    return m3_CallV(fn);
}

static void print_trap(IM3Runtime runtime, M3Result result) {
    M3ErrorInfo info;
    m3_GetErrorInfo(runtime, &info);
    fprintf(stderr, "wasm3_host: %s", result);
    if (info.function) fprintf(stderr, " (function: %s)", m3_GetFunctionName(info.function));
    if (info.message) fprintf(stderr, "; %s", info.message);
    fprintf(stderr, "\n");
}

int main(int argc, char** argv) {
    if (argc < 3) {
        fprintf(stderr, "usage: wasm3_host <runtime.wasm> <biz.wasm>...\n");
        return 2;
    }

    IM3Environment env = m3_NewEnvironment();
    if (!env) return fail("NewEnvironment", NULL);
    IM3Runtime runtime = m3_NewRuntime(env, HOST_STACK_SLOTS, NULL);
    if (!runtime) return fail("NewRuntime", NULL);

    IM3Module modules[MAX_MODULES];
    int count = argc - 1;
    if (count > MAX_MODULES) {
        fprintf(stderr, "wasm3_host: too many modules\n");
        return 2;
    }

    for (int i = 0; i < count; i++) {
        uint32_t size = 0;
        unsigned char* bytes = read_file(argv[i + 1], &size);
        if (!bytes) return 1;
        IM3Module module = NULL;
        M3Result result = m3_ParseModule(env, &module, bytes, size);
        if (result) return fail(argv[i + 1], result);
        const char* name = i == 0 ? "env" : module_name_of(argv[i + 1]);
        /* 去掉 .wasm。名字指针要活过整个进程：wasm3 只保存指针。 */
        char* trimmed = (char*)malloc(strlen(name) + 1);
        if (!trimmed) return fail("malloc", NULL);
        strcpy(trimmed, name);
        size_t len = strlen(trimmed);
        if (len > 5 && strcmp(trimmed + len - 5, ".wasm") == 0) trimmed[len - 5] = '\0';
        m3_SetModuleName(module, trimmed);
        result = m3_LoadModule(runtime, module);
        if (result) return fail(trimmed, result);
        result = link_host(module);
        if (result) return fail("link host", result);
        modules[i] = module;
        /* ParseModule 接手了字节的所有权，不要 free。 */
    }

    for (int i = 0; i < count; i++) {
        M3Result result = call_if_present(modules[i], "__wasm_call_ctors");
        if (result == m3Err_trapExit) return g_exit_code;
        if (result) {
            print_trap(runtime, result);
            return 1;
        }
    }

    IM3Module entry = modules[count - 1];
    IM3Function main_fn = NULL;
    M3Result result = m3_FindFunctionIn(&main_fn, entry, "__original_main");
    if (result) result = m3_FindFunctionIn(&main_fn, entry, "main");
    if (result) return fail("entry", result);

    result = m3_CallV(main_fn);
    if (result == m3Err_trapExit || g_did_exit) return g_exit_code;
    if (result) {
        print_trap(runtime, result);
        return 1;
    }

    int rc = 0;
    if (m3_GetRetCount(main_fn) >= 1 && m3_GetRetType(main_fn, 0) == c_m3Type_i32) {
        const void* ptrs[] = {&rc};
        result = m3_GetResults(main_fn, 1, ptrs);
        if (result) return fail("GetResults", result);
    }
    return rc;
}
