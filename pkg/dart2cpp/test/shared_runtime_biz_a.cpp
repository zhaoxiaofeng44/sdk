// 业务库 A：只包含运行时头，状态必须落在 libdart2cpp_runtime 里。
#include "dart2cpp_lowered.h"

static string _pin;

extern "C" void* biz_a_pool() { return &StringPool::instance(); }

extern "C" int biz_a_make() {
    _pin = string("shared-runtime-token");
    new IntBox(7);
    return GC::objectCount();
}
