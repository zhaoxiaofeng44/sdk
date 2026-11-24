// 对外库的调用约定。只绑定库导出的全局函数，没有原生类方法。
//
// 每个导出符号都是：
//   void symbol(const dart2cpp_slot* args, int32_t argc, dart2cpp_slot* out);
//
// 支持的槽位：
//   int     int64
//   double  IEEE 754 binary64
//   bool    i 为 0 或 1
//   数组    ptr 指向对应标量，count 是元素个数；bool 数组是 uint8 的 0/1
//   bytes   ptr 指向 uint8，count 是字节数
//   字符串  同 bytes，但是 UTF-8，kind 用 TEXT，绑定层把它还原成字符串
//
// 参数指针只在这次调用期间有效，函数返回前宿主会把 out 的内容拷走。
// out 的指针也要保持到函数返回。不要在函数里回调 Dart，也不要留下这些指针。

#ifndef DART2CPP_NATIVE_ABI_H
#define DART2CPP_NATIVE_ABI_H

#include <stdint.h>
#include <string.h>

#ifdef __cplusplus
extern "C" {
#endif

enum {
    D2C_KIND_INT = 1,
    D2C_KIND_DOUBLE = 2,
    D2C_KIND_BOOL = 3,
    D2C_KIND_BYTES = 4,
    D2C_KIND_TEXT = 5,
    D2C_KIND_INT_ARRAY = 6,
    D2C_KIND_DOUBLE_ARRAY = 7,
    D2C_KIND_BOOL_ARRAY = 8
};

typedef struct dart2cpp_slot {
    int32_t kind;
    int32_t count;
    int64_t i;
    double d;
    void* ptr;
} dart2cpp_slot;

typedef void (*dart2cpp_native_fn)(const dart2cpp_slot* args, int32_t argc, dart2cpp_slot* out);

static inline void d2c_set_int(dart2cpp_slot* out, int64_t v) {
    out->kind = D2C_KIND_INT;
    out->count = 1;
    out->i = v;
    out->d = 0;
    out->ptr = 0;
}

static inline void d2c_set_double(dart2cpp_slot* out, double v) {
    out->kind = D2C_KIND_DOUBLE;
    out->count = 1;
    out->i = 0;
    out->d = v;
    out->ptr = 0;
}

static inline void d2c_set_bool(dart2cpp_slot* out, int v) {
    out->kind = D2C_KIND_BOOL;
    out->count = 1;
    out->i = v ? 1 : 0;
    out->d = 0;
    out->ptr = 0;
}

static inline void d2c_set_bytes(dart2cpp_slot* out, int kind, const void* src, int32_t n) {
    static uint8_t buf[512];
    if (n < 0 || src == 0) n = 0;
    if (n > (int32_t)sizeof(buf)) n = (int32_t)sizeof(buf);
    if (n > 0) memcpy(buf, src, (size_t)n);
    out->kind = kind;
    out->count = n;
    out->i = 0;
    out->d = 0;
    out->ptr = n > 0 ? buf : 0;
}

static inline void d2c_set_i64s(dart2cpp_slot* out, const int64_t* src, int32_t n) {
    static int64_t buf[64];
    if (n < 0 || src == 0) n = 0;
    if (n > (int32_t)(sizeof(buf) / sizeof(buf[0]))) n = (int32_t)(sizeof(buf) / sizeof(buf[0]));
    for (int32_t i = 0; i < n; i++) buf[i] = src[i];
    out->kind = D2C_KIND_INT_ARRAY;
    out->count = n;
    out->i = 0;
    out->d = 0;
    out->ptr = n > 0 ? buf : 0;
}

static inline void d2c_set_f64s(dart2cpp_slot* out, const double* src, int32_t n) {
    static double buf[64];
    if (n < 0 || src == 0) n = 0;
    if (n > (int32_t)(sizeof(buf) / sizeof(buf[0]))) n = (int32_t)(sizeof(buf) / sizeof(buf[0]));
    for (int32_t i = 0; i < n; i++) buf[i] = src[i];
    out->kind = D2C_KIND_DOUBLE_ARRAY;
    out->count = n;
    out->i = 0;
    out->d = 0;
    out->ptr = n > 0 ? buf : 0;
}

static inline void d2c_set_bools(dart2cpp_slot* out, const uint8_t* src, int32_t n) {
    static uint8_t buf[64];
    if (n < 0 || src == 0) n = 0;
    if (n > (int32_t)sizeof(buf)) n = (int32_t)sizeof(buf);
    for (int32_t i = 0; i < n; i++) buf[i] = src[i] ? 1 : 0;
    out->kind = D2C_KIND_BOOL_ARRAY;
    out->count = n;
    out->i = 0;
    out->d = 0;
    out->ptr = n > 0 ? buf : 0;
}

#ifdef __cplusplus
}
#endif

#endif  // DART2CPP_NATIVE_ABI_H
