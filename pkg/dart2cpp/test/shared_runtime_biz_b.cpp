// 业务库 B：与 A 链接同一份运行库，应看到同一个字符串池和同一堆。
#include "dart2cpp_lowered.h"

extern "C" void* biz_b_pool() { return &StringPool::instance(); }

extern "C" int biz_b_count() { return GC::objectCount(); }
