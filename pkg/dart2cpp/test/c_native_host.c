/* native_library*_test 用的宿主符号表：模拟 libdemo / libprobe / libecho / libtick。
   与生成的 C 程序和 dart2c.c 一起链接；固件里换成自己的表即可。 */
#include "dart2c.h"

#include <string.h>

static void host_set_int(dart2cpp_slot* out, int64_t v) {
    out->kind = D2C_KIND_INT;
    out->count = 1;
    out->i = v;
    out->d = 0;
    out->ptr = NULL;
}
static void host_set_double(dart2cpp_slot* out, double v) {
    out->kind = D2C_KIND_DOUBLE;
    out->count = 1;
    out->i = 0;
    out->d = v;
    out->ptr = NULL;
}
static void host_set_bool(dart2cpp_slot* out, int v) {
    out->kind = D2C_KIND_BOOL;
    out->count = 1;
    out->i = v ? 1 : 0;
    out->d = 0;
    out->ptr = NULL;
}
static int64_t host_arg_i(const dart2cpp_slot* args, int64_t argc, int i) {
    if (args == NULL || i >= argc) return 0;
    return args[i].i;
}
static DList* host_as_list(const dart2cpp_slot* s) {
    if (s == NULL || s->ptr == NULL) return NULL;
    return (DList*)s->ptr;
}
static int64_t host_list_i(const dart2cpp_slot* s, int i) {
    DList* xs = host_as_list(s);
    if (xs == NULL || xs->data == NULL || i < 0 || i >= xs->data->length) return 0;
    return dval_as_i64(xs->data->items[i]);
}
static double host_list_d(const dart2cpp_slot* s, int i) {
    DList* xs = host_as_list(s);
    if (xs == NULL || xs->data == NULL || i < 0 || i >= xs->data->length) return 0;
    return dval_as_f64(xs->data->items[i]);
}
static int host_list_b(const dart2cpp_slot* s, int i) {
    DList* xs = host_as_list(s);
    if (xs == NULL || xs->data == NULL || i < 0 || i >= xs->data->length) return 0;
    return dval_as_i64(xs->data->items[i]) != 0;
}
static void host_set_i64s_from_list(dart2cpp_slot* out, const dart2cpp_slot* s) {
    static int64_t buf[64];
    int n = s == NULL ? 0 : s->count;
    if (n < 0) n = 0;
    if (n > 64) n = 64;
    for (int i = 0; i < n; i++) buf[i] = host_list_i(s, i);
    out->kind = D2C_KIND_INT_ARRAY;
    out->count = n;
    out->i = 0;
    out->d = 0;
    out->ptr = n > 0 ? buf : NULL;
}
static void host_set_f64s_from_list(dart2cpp_slot* out, const dart2cpp_slot* s) {
    static double buf[64];
    int n = s == NULL ? 0 : s->count;
    if (n < 0) n = 0;
    if (n > 64) n = 64;
    for (int i = 0; i < n; i++) buf[i] = host_list_d(s, i);
    out->kind = D2C_KIND_DOUBLE_ARRAY;
    out->count = n;
    out->i = 0;
    out->d = 0;
    out->ptr = n > 0 ? buf : NULL;
}
static void host_set_bools_from_list(dart2cpp_slot* out, const dart2cpp_slot* s) {
    static uint8_t buf[64];
    int n = s == NULL ? 0 : s->count;
    if (n < 0) n = 0;
    if (n > 64) n = 64;
    for (int i = 0; i < n; i++) buf[i] = (uint8_t)host_list_b(s, i);
    out->kind = D2C_KIND_BOOL_ARRAY;
    out->count = n;
    out->i = 0;
    out->d = 0;
    out->ptr = n > 0 ? buf : NULL;
}
static void host_set_bytes_from_list(dart2cpp_slot* out, int kind, const dart2cpp_slot* s) {
    static uint8_t buf[512];
    int n = s == NULL ? 0 : s->count;
    if (n < 0) n = 0;
    if (kind == D2C_KIND_TEXT) {
        const char* p = s == NULL ? NULL : (const char*)s->ptr;
        if (p == NULL) n = 0;
        if (n > 512) n = 512;
        if (n > 0) memcpy(buf, p, (size_t)n);
    } else {
        if (n > 512) n = 512;
        for (int i = 0; i < n; i++) buf[i] = (uint8_t)host_list_i(s, i);
    }
    out->kind = kind;
    out->count = n;
    out->i = 0;
    out->d = 0;
    out->ptr = n > 0 ? buf : NULL;
}

static int64_t g_add_calls = 0;
static void host_demo_add(const dart2cpp_slot* a, int64_t n, dart2cpp_slot* o) {
    host_set_int(o, host_arg_i(a, n, 0) + host_arg_i(a, n, 1));
}
static void host_demo_scale(const dart2cpp_slot* a, int64_t n, dart2cpp_slot* o) {
    host_set_int(o, host_arg_i(a, n, 0) * host_arg_i(a, n, 1));
}
static void host_probe_add(const dart2cpp_slot* a, int64_t n, dart2cpp_slot* o) {
    g_add_calls++;
    host_set_int(o, host_arg_i(a, n, 0) + host_arg_i(a, n, 1));
}
static void host_probe_add_calls(const dart2cpp_slot* a, int64_t n, dart2cpp_slot* o) {
    (void)a; (void)n;
    host_set_int(o, g_add_calls);
}
static void host_probe_sub(const dart2cpp_slot* a, int64_t n, dart2cpp_slot* o) {
    host_set_int(o, host_arg_i(a, n, 0) - host_arg_i(a, n, 1));
}
static void host_probe_mul(const dart2cpp_slot* a, int64_t n, dart2cpp_slot* o) {
    host_set_int(o, host_arg_i(a, n, 0) * host_arg_i(a, n, 1));
}
static void host_probe_div(const dart2cpp_slot* a, int64_t n, dart2cpp_slot* o) {
    int64_t b = host_arg_i(a, n, 1);
    host_set_int(o, (n < 2 || b == 0) ? 0 : host_arg_i(a, n, 0) / b);
}
static void host_probe_neg(const dart2cpp_slot* a, int64_t n, dart2cpp_slot* o) {
    host_set_int(o, -host_arg_i(a, n, 0));
}
static void host_probe_answer(const dart2cpp_slot* a, int64_t n, dart2cpp_slot* o) {
    (void)a; (void)n;
    host_set_int(o, 42);
}
static void host_probe_argc(const dart2cpp_slot* a, int64_t n, dart2cpp_slot* o) {
    (void)a;
    host_set_int(o, n);
}
static void host_probe_mid(const dart2cpp_slot* a, int64_t n, dart2cpp_slot* o) {
    host_set_int(o, host_arg_i(a, n, 1));
}
static void host_probe_mix(const dart2cpp_slot* a, int64_t n, dart2cpp_slot* o) {
    host_set_int(o, host_arg_i(a, n, 0) - host_arg_i(a, n, 1) + host_arg_i(a, n, 2));
}
static void host_probe_sum4(const dart2cpp_slot* a, int64_t n, dart2cpp_slot* o) {
    host_set_int(o, host_arg_i(a, n, 0) + host_arg_i(a, n, 1) + host_arg_i(a, n, 2) + host_arg_i(a, n, 3));
}
static void host_probe_add_f(const dart2cpp_slot* a, int64_t n, dart2cpp_slot* o) {
    double x = (n > 0 && a != NULL) ? a[0].d : 0;
    double y = (n > 1 && a != NULL) ? a[1].d : 0;
    host_set_double(o, x + y);
}
static void host_probe_and(const dart2cpp_slot* a, int64_t n, dart2cpp_slot* o) {
    int x = (n > 0 && a != NULL && a[0].i != 0);
    int y = (n > 1 && a != NULL && a[1].i != 0);
    host_set_bool(o, x && y);
}
static void host_probe_not(const dart2cpp_slot* a, int64_t n, dart2cpp_slot* o) {
    int v = (n > 0 && a != NULL && a[0].i != 0);
    host_set_bool(o, !v);
}
static void host_probe_sum_ints(const dart2cpp_slot* a, int64_t n, dart2cpp_slot* o) {
    int64_t sum = 0;
    int c = (n > 0 && a != NULL) ? a[0].count : 0;
    for (int i = 0; i < c; i++) sum += host_list_i(a, i);
    host_set_int(o, sum);
}
static void host_probe_ints_echo(const dart2cpp_slot* a, int64_t n, dart2cpp_slot* o) {
    if (n < 1 || a == NULL || a[0].count <= 0) host_set_i64s_from_list(o, NULL);
    else host_set_i64s_from_list(o, a);
}
static void host_probe_sum_doubles(const dart2cpp_slot* a, int64_t n, dart2cpp_slot* o) {
    double sum = 0;
    int c = (n > 0 && a != NULL) ? a[0].count : 0;
    for (int i = 0; i < c; i++) sum += host_list_d(a, i);
    host_set_double(o, sum);
}
static void host_probe_doubles_echo(const dart2cpp_slot* a, int64_t n, dart2cpp_slot* o) {
    if (n < 1 || a == NULL || a[0].count <= 0) host_set_f64s_from_list(o, NULL);
    else host_set_f64s_from_list(o, a);
}
static void host_probe_all_bools(const dart2cpp_slot* a, int64_t n, dart2cpp_slot* o) {
    int ok = 1;
    int c = (n > 0 && a != NULL) ? a[0].count : 0;
    for (int i = 0; i < c; i++) if (!host_list_b(a, i)) ok = 0;
    host_set_bool(o, ok);
}
static void host_probe_bools_echo(const dart2cpp_slot* a, int64_t n, dart2cpp_slot* o) {
    if (n < 1 || a == NULL || a[0].count <= 0) host_set_bools_from_list(o, NULL);
    else host_set_bools_from_list(o, a);
}
static void host_probe_sum_bytes(const dart2cpp_slot* a, int64_t n, dart2cpp_slot* o) {
    int64_t sum = 0;
    int c = (n > 0 && a != NULL) ? a[0].count : 0;
    for (int i = 0; i < c; i++) sum += (uint8_t)host_list_i(a, i);
    host_set_int(o, sum);
}
static void host_probe_bytes_echo(const dart2cpp_slot* a, int64_t n, dart2cpp_slot* o) {
    host_set_bytes_from_list(o, D2C_KIND_BYTES, (n > 0) ? a : NULL);
}
static void host_probe_text_echo(const dart2cpp_slot* a, int64_t n, dart2cpp_slot* o) {
    host_set_bytes_from_list(o, D2C_KIND_TEXT, (n > 0) ? a : NULL);
}
static void host_probe_text_len(const dart2cpp_slot* a, int64_t n, dart2cpp_slot* o) {
    host_set_int(o, (n > 0 && a != NULL) ? a[0].count : 0);
}
static void host_probe_pack(const dart2cpp_slot* a, int64_t n, dart2cpp_slot* o) {
    int64_t v = host_arg_i(a, n, 0);
    double x = (n > 1 && a != NULL) ? a[1].d : 0;
    int flag = (n > 2 && a != NULL && a[2].i != 0);
    int xs = (n > 3 && a != NULL) ? a[3].count : 0;
    int nb = (n > 4 && a != NULL) ? a[4].count : 0;
    int nt = (n > 5 && a != NULL) ? a[5].count : 0;
    host_set_int(o, v + (x > 0 ? 1 : 0) + (flag ? 10 : 0) + xs + nb + nt);
}
static void host_probe_unset(const dart2cpp_slot* a, int64_t n, dart2cpp_slot* o) {
    (void)a; (void)n; (void)o;
}
static void host_echo_double(const dart2cpp_slot* a, int64_t n, dart2cpp_slot* o) {
    host_set_int(o, host_arg_i(a, n, 0) * 2);
}
static void host_echo_id(const dart2cpp_slot* a, int64_t n, dart2cpp_slot* o) {
    host_set_int(o, host_arg_i(a, n, 0));
}
static void host_tick_value(const dart2cpp_slot* a, int64_t n, dart2cpp_slot* o) {
    (void)a; (void)n;
    host_set_int(o, 7);
}

static const dart2cpp_host_symbol k_test_host[] = {
    {"libdemo", "demo_add", host_demo_add},
    {"libdemo", "demo_scale", host_demo_scale},
    {"libprobe", "probe_add", host_probe_add},
    {"libprobe", "probe_add_calls", host_probe_add_calls},
    {"libprobe", "probe_sub", host_probe_sub},
    {"libprobe", "probe_mul", host_probe_mul},
    {"libprobe", "probe_div", host_probe_div},
    {"libprobe", "probe_neg", host_probe_neg},
    {"libprobe", "probe_answer", host_probe_answer},
    {"libprobe", "probe_argc0", host_probe_argc},
    {"libprobe", "probe_argc1", host_probe_argc},
    {"libprobe", "probe_argc3", host_probe_argc},
    {"libprobe", "probe_mid", host_probe_mid},
    {"libprobe", "probe_mix", host_probe_mix},
    {"libprobe", "probe_sum4", host_probe_sum4},
    {"libprobe", "probe_add_f", host_probe_add_f},
    {"libprobe", "probe_and", host_probe_and},
    {"libprobe", "probe_not", host_probe_not},
    {"libprobe", "probe_sum_ints", host_probe_sum_ints},
    {"libprobe", "probe_ints_echo", host_probe_ints_echo},
    {"libprobe", "probe_sum_doubles", host_probe_sum_doubles},
    {"libprobe", "probe_doubles_echo", host_probe_doubles_echo},
    {"libprobe", "probe_all_bools", host_probe_all_bools},
    {"libprobe", "probe_bools_echo", host_probe_bools_echo},
    {"libprobe", "probe_sum_bytes", host_probe_sum_bytes},
    {"libprobe", "probe_bytes_echo", host_probe_bytes_echo},
    {"libprobe", "probe_text_echo", host_probe_text_echo},
    {"libprobe", "probe_text_len", host_probe_text_len},
    {"libprobe", "probe_pack", host_probe_pack},
    {"libprobe", "probe_unset", host_probe_unset},
    {"libecho", "echo_double", host_echo_double},
    {"libecho", "echo_id", host_echo_id},
    {"libtick", "tick_value", host_tick_value},
};

void dart2cpp_host_init(void) {
    dart2cpp_register_host_symbols(k_test_host, (int)(sizeof(k_test_host) / sizeof(k_test_host[0])));
}
