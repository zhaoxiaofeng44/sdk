// ============================================================================
// dart2cpp_lowered.h — OOP-lowered Dart → C++ 运行时库（伞头）
// ============================================================================
// 本头文件为 dart2cpp 编译器（lib/restorer/）生成的 C++ 代码
// 提供完整的运行时支持。实现按功能拆分到同目录子头文件，
// 统一经本伞头包含——生成代码与测试只需 #include 本文件。
//
// 约定：
//   - 标准库 include 与 ASan 探测集中在伞头，子文件不自带标准库依赖；
//   - 子文件按依赖拓扑排列（见下），include 顺序不可随意调换；
//   - 模板与分配/标记热路径保持头内 inline，随每个业务翻译单元实例化；
//   - 进程级状态（GC 堆、调度器、字符串池、输出 sink）和冷路径只在
//     同目录 dart2cpp_*.cpp 定义一份。build_runtime.sh 把它打成
//     libdart2cpp_runtime，多个业务库链接同一份，不再各自编译运行时；
//   - 平台绑定调用全部收敛在 dart2cpp_platform 的静态抽象层中。
//
// 拆分结构（按依赖顺序）：
//   dart2cpp_platform.h    — P. 平台抽象层：PlatformTime / PlatformIO
//   dart2cpp_string.h      — 0. string / StringPool 两层字符串体系
//   dart2cpp_gc.h          — 1-4. AnyGC / GC / 异常层级 / ClassInfo
//   dart2cpp_box.h         — 5-6. Box 类型 / _box / dynAs / TypeFunction 层级
//   dart2cpp_collections.h — 7. 静态集合 MapEntry / Array / Iterator / List / Map / Set
//   dart2cpp_async.h       — 8. Promise / GlobalScheduler / sm_await / AsyncStateMachine
//   dart2cpp_print.h       — 9. 语义包装 dart_print / StringBuffer
//   dart2cpp_string_ops.h  — 10-11. 辅助函数 dart_is / _toStr / dart_str + string_* 方法辅助
//   dart2cpp_datetime.h    — 12. Duration / DateTime / RegExp 包装
//   dart2cpp_helpers.h     — 13-15. 集合辅助 / StreamValue / 表达式辅助
//   dart2cpp_native.h      — 16. 对外库扩展 dart2cppHost* / 宿主登记
// ============================================================================

#ifndef DART2CPP_LOWERED_H
#define DART2CPP_LOWERED_H

#include <algorithm>
#include <cassert>
#include <cctype>
#include <chrono>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <ctime>
#include <functional>
#include <iomanip>
#include <initializer_list>
#include <iostream>
#include <new>
#include <regex>
#include <sstream>
#include <stdexcept>
#include <string>
#include <string_view>
#include <type_traits>
#include <unordered_map>
#include <unordered_set>
#include <vector>

// ASan 下栈扫描需要跳过被毒化（redzone/未使用）的栈槽
#if defined(__SANITIZE_ADDRESS__) || \
    (defined(__has_feature) && __has_feature(address_sanitizer))
#include <sanitizer/asan_interface.h>
#define DART2CPP_ASAN 1
#endif

#include "dart2cpp_platform.h"
#include "dart2cpp_string.h"
#include "dart2cpp_gc.h"
#include "dart2cpp_box.h"
#include "dart2cpp_collections.h"
#include "dart2cpp_async.h"
#include "dart2cpp_print.h"
#include "dart2cpp_string_ops.h"
#include "dart2cpp_datetime.h"
#include "dart2cpp_helpers.h"
#include "dart2cpp_native.h"

#endif // DART2CPP_LOWERED_H
