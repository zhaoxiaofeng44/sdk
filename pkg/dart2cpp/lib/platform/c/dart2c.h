/* ============================================================================
 * dart2c.h — Dart → C 运行时（伞头）
 *
 * 生成的 C 只包含这一份头文件。声明按依赖顺序拆在同目录子头里，
 * 实现拆在 src/，由 dart2c.c 收成一个翻译单元。
 *
 *   dart2c_platform.h    分配、输出、时间、退出
 *   dart2c_object.h      AnyGC / ClassInfo / 字符串句柄 / 精确根 / 异常
 *   dart2c_value.h       DVal 与标量装箱
 *   dart2c_collections.h List / Set / Map
 *   dart2c_async.h       Promise / 调度器
 *   dart2c_string.h      字符串操作与 print
 *   dart2c_runtime.h     DateTime / record / 原生调用 / 类型测试
 *   dart2c_api.h         生成代码用的 _Generic（编译运行库时不包含）
 * ========================================================================== */

#ifndef DART2C_H
#define DART2C_H

#include <setjmp.h>
#include <stddef.h>
#include <stdint.h>
#include <stdbool.h>
#include <assert.h>
#include <stdlib.h>
#include <string.h>
#include <math.h>

#define D2C_NORETURN _Noreturn
#if defined(__GNUC__) || defined(__clang__)
#define D2C_COLD __attribute__((cold))
#define D2C_UNLIKELY(x) __builtin_expect(!!(x), 0)
#else
#define D2C_COLD
#define D2C_UNLIKELY(x) (x)
#endif

#include "dart2c_platform.h"
#include "dart2c_object.h"
#include "dart2c_value.h"
#include "dart2c_collections.h"
#include "dart2c_async.h"
#include "dart2c_string.h"
#include "dart2c_runtime.h"

#ifndef DART2C_INTERNAL
#include "dart2c_api.h"
#endif /* DART2C_INTERNAL */

#endif /* DART2C_H */
