/* dart2c_platform.c — 宿主平台默认实现，以及失败即终止的分配器。
 * 由 dart2c.c 包含，不是独立翻译单元。 */
/* ── 平台接口的默认（宿主）实现 ── */

#ifndef D2C_PLATFORM_CUSTOM
#include <time.h>

void* d2c_malloc(size_t n) { return malloc(n); }
void* d2c_realloc(void* p, size_t n) { return realloc(p, n); }
void d2c_free(void* p) { free(p); }
void d2c_platform_write(int stream, const char* s, size_t n) {
    FILE* f = stream == 2 ? stderr : stdout;
    fwrite(s, 1, n, f);
    if (stream != 2 && n > 0 && s[n - 1] == '\n') fflush(f);
}
int64_t d2c_platform_time_us(void) {
#if defined(TIME_UTC)
    struct timespec ts;
    if (timespec_get(&ts, TIME_UTC) == TIME_UTC)
        return (int64_t)ts.tv_sec * 1000000 + ts.tv_nsec / 1000;
#endif
    return (int64_t)time(NULL) * 1000000;
}
D2C_NORETURN void d2c_platform_exit(int code) {
    fflush(stdout);
    exit(code);
}
#endif

static void d2c_write_cstr(int stream, const char* s) { d2c_platform_write(stream, s, strlen(s)); }

D2C_NORETURN static void d2c_fatal(const char* what, const char* detail) {
    d2c_write_cstr(2, what);
    if (detail != NULL) d2c_write_cstr(2, detail);
    d2c_write_cstr(2, "\n");
    d2c_platform_exit(255);
}

static void* d2c_xalloc(size_t n) {
    void* p = d2c_malloc(n == 0 ? 1 : n);
    if (p == NULL) d2c_fatal("dart2c: out of memory", NULL);
    return p;
}
static void* d2c_xzalloc(size_t n) {
    void* p = d2c_xalloc(n);
    memset(p, 0, n);
    return p;
}
static void* d2c_xrealloc(void* p, size_t n) {
    void* q = d2c_realloc(p, n == 0 ? 1 : n);
    if (q == NULL) d2c_fatal("dart2c: out of memory", NULL);
    return q;
}

