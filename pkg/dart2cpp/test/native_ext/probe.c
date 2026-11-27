#include "dart2cpp_native_abi.h" /* C 运行库内（与 C++ 版布局一致） */

/* 全局函数。只导出这些符号，没有类方法。 */

static int64_t g_add_calls = 0;

static int64_t arg_int(const dart2cpp_slot* args, int32_t argc, int32_t i) {
    if (args == 0 || i >= argc) return 0;
    return args[i].i;
}

void probe_add(const dart2cpp_slot* args, int32_t argc, dart2cpp_slot* out) {
    g_add_calls++;
    d2c_set_int(out, arg_int(args, argc, 0) + arg_int(args, argc, 1));
}

void probe_add_calls(const dart2cpp_slot* args, int32_t argc, dart2cpp_slot* out) {
    (void)args;
    (void)argc;
    d2c_set_int(out, g_add_calls);
}

void probe_sub(const dart2cpp_slot* args, int32_t argc, dart2cpp_slot* out) {
    d2c_set_int(out, arg_int(args, argc, 0) - arg_int(args, argc, 1));
}

void probe_mul(const dart2cpp_slot* args, int32_t argc, dart2cpp_slot* out) {
    d2c_set_int(out, arg_int(args, argc, 0) * arg_int(args, argc, 1));
}

void probe_div(const dart2cpp_slot* args, int32_t argc, dart2cpp_slot* out) {
    int64_t b = arg_int(args, argc, 1);
    if (argc < 2 || args == 0 || b == 0) {
        d2c_set_int(out, 0);
        return;
    }
    d2c_set_int(out, args[0].i / b);
}

void probe_neg(const dart2cpp_slot* args, int32_t argc, dart2cpp_slot* out) {
    d2c_set_int(out, -arg_int(args, argc, 0));
}

void probe_answer(const dart2cpp_slot* args, int32_t argc, dart2cpp_slot* out) {
    (void)args;
    (void)argc;
    d2c_set_int(out, 42);
}

void probe_argc0(const dart2cpp_slot* args, int32_t argc, dart2cpp_slot* out) {
    (void)args;
    d2c_set_int(out, argc);
}

void probe_argc1(const dart2cpp_slot* args, int32_t argc, dart2cpp_slot* out) {
    (void)args;
    d2c_set_int(out, argc);
}

void probe_argc3(const dart2cpp_slot* args, int32_t argc, dart2cpp_slot* out) {
    (void)args;
    d2c_set_int(out, argc);
}

void probe_mid(const dart2cpp_slot* args, int32_t argc, dart2cpp_slot* out) {
    d2c_set_int(out, arg_int(args, argc, 1));
}

void probe_mix(const dart2cpp_slot* args, int32_t argc, dart2cpp_slot* out) {
    d2c_set_int(out, arg_int(args, argc, 0) - arg_int(args, argc, 1) + arg_int(args, argc, 2));
}

void probe_sum4(const dart2cpp_slot* args, int32_t argc, dart2cpp_slot* out) {
    d2c_set_int(out, arg_int(args, argc, 0) + arg_int(args, argc, 1) +
                        arg_int(args, argc, 2) + arg_int(args, argc, 3));
}

void probe_add_f(const dart2cpp_slot* args, int32_t argc, dart2cpp_slot* out) {
    double a = (argc > 0 && args != 0) ? args[0].d : 0;
    double b = (argc > 1 && args != 0) ? args[1].d : 0;
    d2c_set_double(out, a + b);
}

void probe_and(const dart2cpp_slot* args, int32_t argc, dart2cpp_slot* out) {
    int a = (argc > 0 && args != 0 && args[0].i != 0) ? 1 : 0;
    int b = (argc > 1 && args != 0 && args[1].i != 0) ? 1 : 0;
    d2c_set_bool(out, a && b);
}

void probe_not(const dart2cpp_slot* args, int32_t argc, dart2cpp_slot* out) {
    int v = (argc > 0 && args != 0 && args[0].i != 0) ? 1 : 0;
    d2c_set_bool(out, !v);
}

void probe_sum_ints(const dart2cpp_slot* args, int32_t argc, dart2cpp_slot* out) {
    int64_t sum = 0;
    if (argc > 0 && args != 0 && args[0].ptr != 0 && args[0].count > 0) {
        const int64_t* p = (const int64_t*)args[0].ptr;
        for (int32_t i = 0; i < args[0].count; i++) sum += p[i];
    }
    d2c_set_int(out, sum);
}

void probe_ints_echo(const dart2cpp_slot* args, int32_t argc, dart2cpp_slot* out) {
    if (argc < 1 || args == 0 || args[0].ptr == 0 || args[0].count <= 0) {
        d2c_set_i64s(out, 0, 0);
        return;
    }
    d2c_set_i64s(out, (const int64_t*)args[0].ptr, args[0].count);
}

void probe_sum_doubles(const dart2cpp_slot* args, int32_t argc, dart2cpp_slot* out) {
    double sum = 0;
    if (argc > 0 && args != 0 && args[0].ptr != 0 && args[0].count > 0) {
        const double* p = (const double*)args[0].ptr;
        for (int32_t i = 0; i < args[0].count; i++) sum += p[i];
    }
    d2c_set_double(out, sum);
}

void probe_doubles_echo(const dart2cpp_slot* args, int32_t argc, dart2cpp_slot* out) {
    if (argc < 1 || args == 0 || args[0].ptr == 0 || args[0].count <= 0) {
        d2c_set_f64s(out, 0, 0);
        return;
    }
    d2c_set_f64s(out, (const double*)args[0].ptr, args[0].count);
}

void probe_all_bools(const dart2cpp_slot* args, int32_t argc, dart2cpp_slot* out) {
    int ok = 1;
    if (argc > 0 && args != 0 && args[0].ptr != 0) {
        const uint8_t* p = (const uint8_t*)args[0].ptr;
        for (int32_t i = 0; i < args[0].count; i++) {
            if (p[i] == 0) ok = 0;
        }
    }
    d2c_set_bool(out, ok);
}

void probe_bools_echo(const dart2cpp_slot* args, int32_t argc, dart2cpp_slot* out) {
    if (argc < 1 || args == 0 || args[0].ptr == 0 || args[0].count <= 0) {
        d2c_set_bools(out, 0, 0);
        return;
    }
    d2c_set_bools(out, (const uint8_t*)args[0].ptr, args[0].count);
}

void probe_sum_bytes(const dart2cpp_slot* args, int32_t argc, dart2cpp_slot* out) {
    int64_t sum = 0;
    if (argc > 0 && args != 0 && args[0].ptr != 0 && args[0].count > 0) {
        const uint8_t* p = (const uint8_t*)args[0].ptr;
        for (int32_t i = 0; i < args[0].count; i++) sum += p[i];
    }
    d2c_set_int(out, sum);
}

void probe_bytes_echo(const dart2cpp_slot* args, int32_t argc, dart2cpp_slot* out) {
    const void* p = (argc > 0 && args != 0) ? args[0].ptr : 0;
    int32_t n = (argc > 0 && args != 0) ? args[0].count : 0;
    d2c_set_bytes(out, D2C_KIND_BYTES, p, n);
}

void probe_text_echo(const dart2cpp_slot* args, int32_t argc, dart2cpp_slot* out) {
    const void* p = (argc > 0 && args != 0) ? args[0].ptr : 0;
    int32_t n = (argc > 0 && args != 0) ? args[0].count : 0;
    d2c_set_bytes(out, D2C_KIND_TEXT, p, n);
}

void probe_text_len(const dart2cpp_slot* args, int32_t argc, dart2cpp_slot* out) {
    int32_t n = (argc > 0 && args != 0) ? args[0].count : 0;
    d2c_set_int(out, n);
}

void probe_pack(const dart2cpp_slot* args, int32_t argc, dart2cpp_slot* out) {
    int64_t n = arg_int(args, argc, 0);
    double x = (argc > 1 && args != 0) ? args[1].d : 0;
    int flag = (argc > 2 && args != 0 && args[2].i != 0) ? 1 : 0;
    int32_t xs = (argc > 3 && args != 0) ? args[3].count : 0;
    int32_t nb = (argc > 4 && args != 0) ? args[4].count : 0;
    int32_t nt = (argc > 5 && args != 0) ? args[5].count : 0;
    d2c_set_int(out, n + (x > 0 ? 1 : 0) + (flag ? 10 : 0) + xs + nb + nt);
}

void probe_unset(const dart2cpp_slot* args, int32_t argc, dart2cpp_slot* out) {
    (void)args;
    (void)argc;
    (void)out;
}
