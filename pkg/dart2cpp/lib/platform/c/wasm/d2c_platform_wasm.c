/* wasm 模块里的平台层。
 * 内存是运行库模块导出、业务模块导入的同一块线性内存。
 * 堆从链接器的 __heap_base 开始，业务静态数据放在它前面的保留区里。
 * 输出、时间和退出经 host 导入交给嵌入的 wasm3 宿主，不走 WASI。 */
#include <stdarg.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>

extern unsigned char __heap_base;
extern unsigned char __heap_end;

__attribute__((import_module("host"), import_name("write")))
void host_write(int stream, int ptr, int len);

__attribute__((import_module("host"), import_name("time_us")))
long long host_time_us(void);

__attribute__((import_module("host"), import_name("exit")))
void host_exit(int code);

static uint8_t* heap_bump;
static uint8_t* heap_limit;

typedef struct FreeBlock {
    size_t size;
    struct FreeBlock* next;
} FreeBlock;

static FreeBlock* freelist;

static void heap_init(void) {
    if (heap_bump != NULL) return;
    uintptr_t start = ((uintptr_t)&__heap_base + 15u) & ~(uintptr_t)15u;
    heap_bump = (uint8_t*)start;
    heap_limit = &__heap_end;
}

static size_t payload_size(size_t n) {
    if (n < sizeof(FreeBlock)) n = sizeof(FreeBlock);
    return (n + 15u) & ~(size_t)15u;
}

void* malloc(size_t n) {
    heap_init();
    size_t need = payload_size(n == 0 ? 1 : n);
    FreeBlock** link = &freelist;
    while (*link != NULL) {
        if ((*link)->size >= need) {
            FreeBlock* block = *link;
            *link = block->next;
            return block;
        }
        link = &(*link)->next;
    }
    if (heap_bump + sizeof(size_t) + need > heap_limit) return NULL;
    size_t* header = (size_t*)heap_bump;
    *header = need;
    heap_bump += sizeof(size_t) + need;
    return header + 1;
}

void free(void* p) {
    if (p == NULL) return;
    size_t* header = (size_t*)p - 1;
    FreeBlock* block = (FreeBlock*)p;
    block->size = *header;
    block->next = freelist;
    freelist = block;
}

void* realloc(void* p, size_t n) {
    if (p == NULL) return malloc(n);
    if (n == 0) {
        free(p);
        return NULL;
    }
    size_t old = *((size_t*)p - 1);
    size_t need = payload_size(n);
    if (need <= old) {
        *((size_t*)p - 1) = need;
        return p;
    }
    void* neu = malloc(n);
    if (neu == NULL) return NULL;
    memcpy(neu, p, old < n ? old : n);
    free(p);
    return neu;
}

void* calloc(size_t count, size_t size) {
    size_t n = count * size;
    void* p = malloc(n);
    if (p != NULL) memset(p, 0, n);
    return p;
}

void* d2c_malloc(size_t n) { return malloc(n); }
void* d2c_realloc(void* p, size_t n) { return realloc(p, n); }
void d2c_free(void* p) { free(p); }

void d2c_platform_write(int stream, const char* s, size_t n) {
    if (s == NULL || n == 0) return;
    host_write(stream, (int)(uintptr_t)s, (int)n);
}

int64_t d2c_platform_time_us(void) { return (int64_t)host_time_us(); }

static void (*exit_hooks[16])(void);
static int exit_hook_n;

int atexit(void (*fn)(void)) {
    if (fn != NULL && exit_hook_n < 16) exit_hooks[exit_hook_n++] = fn;
    return 0;
}

_Noreturn void d2c_platform_exit(int code) {
    int n = exit_hook_n;
    exit_hook_n = 0;
    while (n > 0) {
        void (*fn)(void) = exit_hooks[--n];
        if (fn) fn();
    }
    host_exit(code);
    for (;;) {
    }
}

_Noreturn void abort(void) { d2c_platform_exit(134); }

int* __errno_location(void) {
    static int value;
    return &value;
}

/* setjmp/longjmp 不在任何 wasm 模块里实现。try 的帧、异常种类和消息
 * 跟 GC、字符串池一样放在运行库那一块共享内存里；跳转本身由宿主完成，
 * 这样业务模块和运行库抛出的异常回到同一条帧链。 */

double fabs(double x) { return x < 0 ? -x : x; }

double fmod(double a, double b) {
    if (b == 0) return 0;
    double q = (double)(int64_t)(a / b);
    return a - q * b;
}

static void append_char(char* buf, size_t n, size_t* at, char c) {
    if (*at + 1 < n && buf != NULL) buf[*at] = c;
    (*at)++;
}

static void append_str(char* buf, size_t n, size_t* at, const char* s) {
    if (s == NULL) s = "(null)";
    while (*s) append_char(buf, n, at, *s++);
}

static void append_u64(char* buf, size_t n, size_t* at, unsigned long long v, int base, int upper) {
    char tmp[64];
    int i = 0;
    const char* digits = upper ? "0123456789ABCDEF" : "0123456789abcdef";
    if (v == 0) tmp[i++] = '0';
    while (v > 0 && i < (int)sizeof tmp) {
        tmp[i++] = digits[v % (unsigned)base];
        v /= (unsigned)base;
    }
    while (i > 0) append_char(buf, n, at, tmp[--i]);
}

static void append_i64(char* buf, size_t n, size_t* at, long long v) {
    unsigned long long u;
    if (v < 0) {
        append_char(buf, n, at, '-');
        u = (unsigned long long)(-(v + 1)) + 1ull;
    } else {
        u = (unsigned long long)v;
    }
    append_u64(buf, n, at, u, 10, 0);
}

int vsnprintf(char* buf, size_t n, const char* fmt, va_list ap) {
    size_t at = 0;
    if (fmt == NULL) fmt = "";
    while (*fmt) {
        if (*fmt != '%') {
            append_char(buf, n, &at, *fmt++);
            continue;
        }
        fmt++;
        int prec = -1;
        if (*fmt == '.') {
            fmt++;
            if (*fmt == '*') {
                prec = va_arg(ap, int);
                fmt++;
            } else {
                prec = 0;
                while (*fmt >= '0' && *fmt <= '9') prec = prec * 10 + (*fmt++ - '0');
            }
        }
        int length = 0;
        while (*fmt == 'l') {
            length++;
            fmt++;
        }
        char spec = *fmt ? *fmt++ : '\0';
        if (spec == '%') {
            append_char(buf, n, &at, '%');
        } else if (spec == 's') {
            append_str(buf, n, &at, va_arg(ap, const char*));
        } else if (spec == 'c') {
            append_char(buf, n, &at, (char)va_arg(ap, int));
        } else if (spec == 'd' || spec == 'i') {
            long long v = length >= 2 ? va_arg(ap, long long) : va_arg(ap, int);
            append_i64(buf, n, &at, v);
        } else if (spec == 'u' || spec == 'x' || spec == 'X') {
            unsigned long long v = length >= 2 ? va_arg(ap, unsigned long long) : va_arg(ap, unsigned);
            append_u64(buf, n, &at, v, spec == 'u' ? 10 : 16, spec == 'X');
        } else if (spec == 'p') {
            append_str(buf, n, &at, "0x");
            append_u64(buf, n, &at, (unsigned long long)(uintptr_t)va_arg(ap, void*), 16, 0);
        } else if (spec == 'f' || spec == 'e' || spec == 'E' || spec == 'g' || spec == 'G') {
            double v = va_arg(ap, double);
            if (v < 0) {
                append_char(buf, n, &at, '-');
                v = -v;
            }
            if (prec < 0) prec = 6;
            if (prec > 12) prec = 12;
            long long ip = (long long)v;
            double frac = v - (double)ip;
            long long scale = 1;
            for (int i = 0; i < prec; i++) scale *= 10;
            long long fp = (long long)(frac * (double)scale + 0.5);
            if (fp >= scale) {
                ip++;
                fp -= scale;
            }
            append_i64(buf, n, &at, ip);
            if (prec > 0) {
                append_char(buf, n, &at, '.');
                long long pad = scale / 10;
                while (pad > 0) {
                    append_char(buf, n, &at, (char)('0' + (fp / pad) % 10));
                    pad /= 10;
                }
            }
            (void)spec;
        } else {
            append_char(buf, n, &at, '%');
            if (spec) append_char(buf, n, &at, spec);
        }
    }
    if (n > 0 && buf != NULL) buf[at < n ? at : n - 1] = '\0';
    return (int)at;
}

int snprintf(char* buf, size_t n, const char* fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    int r = vsnprintf(buf, n, fmt, ap);
    va_end(ap);
    return r;
}

long long strtoll(const char* s, char** end, int base) {
    if (s == NULL) {
        if (end) *end = NULL;
        return 0;
    }
    while (*s == ' ' || *s == '\t') s++;
    int sign = 1;
    if (*s == '+' || *s == '-') {
        if (*s == '-') sign = -1;
        s++;
    }
    if (base == 0) base = 10;
    unsigned long long v = 0;
    const char* start = s;
    while (*s) {
        int d;
        if (*s >= '0' && *s <= '9') d = *s - '0';
        else if (*s >= 'a' && *s <= 'z') d = *s - 'a' + 10;
        else if (*s >= 'A' && *s <= 'Z') d = *s - 'A' + 10;
        else break;
        if (d >= base) break;
        v = v * (unsigned)base + (unsigned)d;
        s++;
    }
    if (end) *end = (char*)s;
    (void)start;
    if (sign < 0) return v == 0 ? 0 : -(long long)v;
    return (long long)v;
}

long strtol(const char* s, char** end, int base) {
    if (s == NULL) {
        if (end) *end = NULL;
        return 0;
    }
    while (*s == ' ' || *s == '\t') s++;
    int sign = 1;
    if (*s == '+' || *s == '-') {
        if (*s == '-') sign = -1;
        s++;
    }
    if (base == 0) base = 10;
    long v = 0;
    const char* start = s;
    while (*s) {
        int d;
        if (*s >= '0' && *s <= '9') d = *s - '0';
        else if (*s >= 'a' && *s <= 'z') d = *s - 'a' + 10;
        else if (*s >= 'A' && *s <= 'Z') d = *s - 'A' + 10;
        else break;
        if (d >= base) break;
        v = v * base + d;
        s++;
    }
    if (end) *end = (char*)(s == start ? s : s);
    return sign < 0 ? -v : v;
}

double strtod(const char* s, char** end) {
    if (s == NULL) {
        if (end) *end = NULL;
        return 0;
    }
    while (*s == ' ' || *s == '\t') s++;
    int sign = 1;
    if (*s == '+' || *s == '-') {
        if (*s == '-') sign = -1;
        s++;
    }
    double v = 0;
    const char* start = s;
    while (*s >= '0' && *s <= '9') {
        v = v * 10 + (*s - '0');
        s++;
    }
    if (*s == '.') {
        s++;
        double place = 0.1;
        while (*s >= '0' && *s <= '9') {
            v += (*s - '0') * place;
            place *= 0.1;
            s++;
        }
    }
    if (*s == 'e' || *s == 'E') {
        s++;
        int esign = 1;
        if (*s == '+' || *s == '-') {
            if (*s == '-') esign = -1;
            s++;
        }
        int exp = 0;
        while (*s >= '0' && *s <= '9') {
            exp = exp * 10 + (*s - '0');
            s++;
        }
        double scale = 1;
        for (int i = 0; i < exp; i++) scale *= 10;
        if (esign < 0) v /= scale;
        else v *= scale;
    }
    if (end) *end = (char*)(s == start ? start : s);
    return sign < 0 ? -v : v;
}
