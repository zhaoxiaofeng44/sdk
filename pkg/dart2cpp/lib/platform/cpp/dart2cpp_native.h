// dart2cpp 运行时拆分文件 — 经伞头 dart2cpp_lowered.h 使用，请勿单独包含。
// 依赖 string / List，因此排在集合头之后。

#ifndef DART2CPP_NATIVE_H
#define DART2CPP_NATIVE_H

#include "dart2cpp_native_abi.h"

// ============================================================================
// 对外库扩展。生成代码里的三个同名函数直接落到这里：
//   dart2cppHostLoadLibrary / dart2cppHostLookup / dart2cppHostCall
// Dart VM 上的另一套实现是 lib/native/native_host.dart。加载和查符号的失败
// 约定相同（成功返回非 0 句柄，失败返回 0）。
//
// 只绑定库导出的全局函数，没有原生类方法。被调符号的约定见
// dart2cpp_native_abi.h：一个 dart2cpp_slot 数组进，一个 slot 出。
//
// 原生目标用 dlopen / dlsym。wasm 没有 dlopen，宿主在程序加载库之前
// 调用 dart2cpp_host_register 把模块名和符号登记进来。登记的 fn 必须是
// dart2cpp_native_fn。
// ============================================================================

int64_t dart2cppHostLoadLibrary(string name);
int64_t dart2cppHostLoadedCount();
int64_t dart2cppHostLookup(int64_t handle, string symbol);
void dart2cppHostCall(int64_t fn, const dart2cpp_slot* args, int64_t argc, dart2cpp_slot* out);

/// 登记一个全局符号，供 wasm 宿主或进程内扩展使用。
/// fn 的签名是 dart2cpp_native_fn。
extern "C" void dart2cpp_host_register(const char* library, const char* symbol, void* fn);

#endif  // DART2CPP_NATIVE_H
