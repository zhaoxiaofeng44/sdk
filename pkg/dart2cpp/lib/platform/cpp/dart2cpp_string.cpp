// dart2cpp_string.cpp — 进程内唯一字符串池。
// StringPool::instance() 不能是头内 inline：那样每个业务共享库
// 都会有自己的函数局部 static，字符串无法跨业务复用。

#include "dart2cpp_lowered.h"

StringPool& StringPool::instance() {
    static StringPool pool;
    return pool;
}
