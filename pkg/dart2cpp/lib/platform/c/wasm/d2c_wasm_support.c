/* 每个 wasm 模块各自带一份无状态内存函数。
 * 编译器会把结构体拷贝降成 memcpy，不能让它变成跨模块导入。 */
#include <stddef.h>

void* memcpy(void* dst, const void* src, size_t n) {
    unsigned char* d = (unsigned char*)dst;
    const unsigned char* s = (const unsigned char*)src;
    for (size_t i = 0; i < n; i++) d[i] = s[i];
    return dst;
}

void* memmove(void* dst, const void* src, size_t n) {
    unsigned char* d = (unsigned char*)dst;
    const unsigned char* s = (const unsigned char*)src;
    if (d == s || n == 0) return dst;
    if (d < s) {
        for (size_t i = 0; i < n; i++) d[i] = s[i];
    } else {
        for (size_t i = n; i > 0; i--) d[i - 1] = s[i - 1];
    }
    return dst;
}

void* memset(void* dst, int c, size_t n) {
    unsigned char* d = (unsigned char*)dst;
    for (size_t i = 0; i < n; i++) d[i] = (unsigned char)c;
    return dst;
}

int memcmp(const void* a, const void* b, size_t n) {
    const unsigned char* x = (const unsigned char*)a;
    const unsigned char* y = (const unsigned char*)b;
    for (size_t i = 0; i < n; i++) {
        if (x[i] != y[i]) return x[i] < y[i] ? -1 : 1;
    }
    return 0;
}

size_t strlen(const char* s) {
    size_t n = 0;
    if (s == NULL) return 0;
    while (s[n] != 0) n++;
    return n;
}

int strcmp(const char* a, const char* b) {
    if (a == NULL || b == NULL) return a == b ? 0 : (a == NULL ? -1 : 1);
    while (*a != 0 && *a == *b) {
        a++;
        b++;
    }
    return (unsigned char)*a - (unsigned char)*b;
}

char* strchr(const char* s, int c) {
    if (s == NULL) return NULL;
    unsigned char want = (unsigned char)c;
    while (*s) {
        if ((unsigned char)*s == want) return (char*)s;
        s++;
    }
    return want == 0 ? (char*)s : NULL;
}

char* strstr(const char* hay, const char* needle) {
    if (hay == NULL || needle == NULL) return NULL;
    if (*needle == 0) return (char*)hay;
    for (; *hay; hay++) {
        const char* h = hay;
        const char* n = needle;
        while (*h && *n && *h == *n) {
            h++;
            n++;
        }
        if (*n == 0) return (char*)hay;
    }
    return NULL;
}
