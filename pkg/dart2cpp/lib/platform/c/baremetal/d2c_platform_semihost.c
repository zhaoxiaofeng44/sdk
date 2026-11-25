/* Cortex-M 裸机平台层：ARM semihosting 输出 / 计时 / 退出，newlib malloc 作为堆。
 * 编译 dart2c.c 时加 -DD2C_PLATFORM_CUSTOM，再链接本文件。
 * 换到真实板子时，只需把 d2c_platform_write 接到 UART、time 接到定时器、
 * exit 改成复位或停机；堆范围由链接脚本的 __heap_start__ / __heap_end__ 决定。 */
#include "dart2c.h"

#include <errno.h>
#include <stdlib.h>

enum {
    SYS_OPEN = 0x01,
    SYS_WRITE = 0x05,
    SYS_CLOCK = 0x10,
    SYS_EXIT = 0x18,
    SYS_EXIT_EXTENDED = 0x20,
    ADP_STOPPED_APPLICATION_EXIT = 0x20026,
    ADP_STOPPED_RUN_TIME_ERROR = 0x20023,
};

static int semihost(int op, const void* arg) {
    register int r0 __asm__("r0") = op;
    register const void* r1 __asm__("r1") = arg;
    __asm__ volatile("bkpt 0xab" : "+r"(r0) : "r"(r1) : "memory");
    return r0;
}

/* ":tt" 以 "w"(4) 打开是标准输出，以 "a"(8) 打开是标准错误。 */
static int g_tt[3] = {-1, -1, -1};

static int tt_handle(int stream) {
    if (g_tt[stream] < 0) {
        const uintptr_t args[3] = {(uintptr_t)":tt", stream == 2 ? 8u : 4u, 3u};
        g_tt[stream] = semihost(SYS_OPEN, args);
    }
    return g_tt[stream];
}

void* d2c_malloc(size_t n) { return malloc(n); }
void* d2c_realloc(void* p, size_t n) { return realloc(p, n); }
void d2c_free(void* p) { free(p); }

void d2c_platform_write(int stream, const char* s, size_t n) {
    if (n == 0) return;
    const uintptr_t args[3] = {(uintptr_t)tt_handle(stream == 2 ? 2 : 1), (uintptr_t)s, n};
    semihost(SYS_WRITE, args);
}

/* SYS_CLOCK 是程序启动以来的百分之一秒。 */
int64_t d2c_platform_time_us(void) { return (int64_t)semihost(SYS_CLOCK, NULL) * 10000; }

D2C_NORETURN void d2c_platform_exit(int code) {
    const uintptr_t args[2] = {ADP_STOPPED_APPLICATION_EXIT, (uintptr_t)code};
    semihost(SYS_EXIT_EXTENDED, args);
    semihost(SYS_EXIT, (const void*)(uintptr_t)(code == 0 ? ADP_STOPPED_APPLICATION_EXIT
                                                           : ADP_STOPPED_RUN_TIME_ERROR));
    for (;;) {
    }
}

/* newlib malloc 的底层；堆用尽时返回失败，由 d2c_malloc 的调用方报 OOM。 */
extern char __heap_start__[], __heap_end__[];

void* _sbrk(ptrdiff_t incr);
void* _sbrk(ptrdiff_t incr) {
    static char* brk = __heap_start__;
    if (incr > __heap_end__ - brk) {
        errno = ENOMEM;
        return (void*)-1;
    }
    char* old = brk;
    brk += incr;
    return old;
}
