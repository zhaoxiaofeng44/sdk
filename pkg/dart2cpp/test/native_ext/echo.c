#include "dart2cpp_native_abi.h"

/* 第二个库，用来确认不同库名不会串符号。 */

void echo_double(const dart2cpp_slot* args, int32_t argc, dart2cpp_slot* out) {
    int64_t v = (argc > 0 && args != 0) ? args[0].i : 0;
    d2c_set_int(out, v * 2);
}

void echo_id(const dart2cpp_slot* args, int32_t argc, dart2cpp_slot* out) {
    int64_t v = (argc > 0 && args != 0) ? args[0].i : 0;
    d2c_set_int(out, v);
}
