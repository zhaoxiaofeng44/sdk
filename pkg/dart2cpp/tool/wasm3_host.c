// ============================================================================
// wasm3_host.c — 原生 wasm 宿主：用 wasm3 运行库（third_party/wasm3）加载
// Emscripten standalone wasm（-sSTANDALONE_WASM=1 产物）并执行。
//
// WASI 由 wasm3 自带的原始 POSIX 实现（m3_api_wasi.c/m3_api_libc.c）提供，
// stdout/stderr 直通宿主进程；proc_exit 通过 m3Err_trapWasiExit 返回退出码。
//
// 用法: wasm3_host <file.wasm> [guest args...]
// 编译: cc -O2 -Dd_m3HasWASI -I third_party/wasm3/source \
//           third_party/wasm3/source/*.c(排除 m3_api_uvwasi.c) \
//           tool/wasm3_host.c -o cpp_output/wasm3_host
// ============================================================================
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "m3_env.h"
#include "m3_api_libc.h"
#include "m3_api_wasi.h"
#include "wasm3.h"

#define HOST_STACK_SIZE (64 * 1024)
#define MAX_WASM_SIZE (256 * 1024 * 1024)

static int fail(const char* what, M3Result err) {
    fprintf(stderr, "wasm3_host: %s: %s\n", what, err ? err : "failed");
    return 1;
}

int main(int argc, const char* argv[]) {
    if (argc < 2) {
        fprintf(stderr, "usage: wasm3_host <file.wasm> [guest args...]\n");
        return 2;
    }

    FILE* f = fopen(argv[1], "rb");
    if (!f) {
        fprintf(stderr, "wasm3_host: cannot open %s\n", argv[1]);
        return 1;
    }
    fseek(f, 0, SEEK_END);
    long size = ftell(f);
    fseek(f, 0, SEEK_SET);
    if (size < 8 || size > MAX_WASM_SIZE) {
        fprintf(stderr, "wasm3_host: invalid wasm size %ld\n", size);
        fclose(f);
        return 1;
    }
    unsigned char* wasm = (unsigned char*)malloc((size_t)size);
    if (!wasm || fread(wasm, 1, (size_t)size, f) != (size_t)size) {
        fprintf(stderr, "wasm3_host: read failed\n");
        fclose(f);
        return 1;
    }
    fclose(f);

    M3Result result;
    IM3Environment env = m3_NewEnvironment();
    if (!env) return fail("NewEnvironment", NULL);
    IM3Runtime runtime = m3_NewRuntime(env, HOST_STACK_SIZE, NULL);
    if (!runtime) return fail("NewRuntime", NULL);

    IM3Module module = NULL;
    result = m3_ParseModule(env, &module, wasm, (u32)size);
    if (result) return fail("ParseModule", result);

    result = m3_LoadModule(runtime, module);
    if (result) return fail("LoadModule", result);

    result = m3_LinkLibC(module);
    if (result) return fail("LinkLibC", result);
    result = m3_LinkWASI(module);
    if (result) return fail("LinkWASI", result);

    IM3Function start = NULL;
    result = m3_FindFunction(&start, runtime, "_start");
    if (result) return fail("FindFunction(_start)", result);

    m3_wasi_context_t* wasi_ctx = m3_GetWasiContext();
    wasi_ctx->argc = argc - 1;
    wasi_ctx->argv = argv + 1;

    result = m3_CallArgv(start, 0, NULL);
    if (result == m3Err_trapWasiExit) {
        return wasi_ctx->exit_code;
    }
    if (result) {
        M3ErrorInfo info;
        m3_GetErrorInfo(runtime, &info);
        fprintf(stderr, "wasm3_host: Call(_start): %s (function: %s)%s%s\n",
                result, info.function ? m3_GetFunctionName(info.function) : "?",
                info.message ? "; " : "", info.message ? info.message : "");
#ifdef d_m3RecordBacktraces
        for (IM3BacktraceFrame f = runtime->backtrace.frames; f; f = f->next) {
            fprintf(stderr, "  at %s (module offset 0x%x)\n",
                    f->function ? m3_GetFunctionName(f->function) : "?", f->moduleOffset);
        }
#endif
        return 1;
    }
    return 0;
}
