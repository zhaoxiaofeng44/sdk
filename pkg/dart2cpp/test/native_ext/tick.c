#include "dart2cpp_native_abi.h"

/* 用来观察库是在第一次方法调用时才加载。 */

void tick_value(const dart2cpp_slot* args, int32_t argc, dart2cpp_slot* out) {
    (void)args;
    (void)argc;
    d2c_set_int(out, 7);
}
