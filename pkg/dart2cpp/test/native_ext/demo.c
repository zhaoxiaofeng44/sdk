#include "dart2cpp_native_abi.h" /* C 运行库内（与 C++ 版布局一致） */

/* 全局函数。约定见 dart2cpp_native_abi.h。 */

void demo_add(const dart2cpp_slot* args, int32_t argc, dart2cpp_slot* out) {
    int64_t a = (argc > 0 && args != 0) ? args[0].i : 0;
    int64_t b = (argc > 1 && args != 0) ? args[1].i : 0;
    d2c_set_int(out, a + b);
}

void demo_scale(const dart2cpp_slot* args, int32_t argc, dart2cpp_slot* out) {
    int64_t x = (argc > 0 && args != 0) ? args[0].i : 0;
    int64_t factor = (argc > 1 && args != 0) ? args[1].i : 0;
    d2c_set_int(out, x * factor);
}
