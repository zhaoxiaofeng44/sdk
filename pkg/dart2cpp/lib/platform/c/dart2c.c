#define DART2C_INTERNAL
#include "dart2c.h"

/* 运行库收成一个翻译单元，ClassInfo 用 static const。 */
#define D2C_CONST static const

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdarg.h>
#include <float.h>

/* 跨模块内部函数声明（全运行库收进同一翻译单元，均为 static）。 */
static String dstr_intern(const char* s, size_t n);
static String string_intern_c_str(const char* s);
static String dstr_join(int n, const String* parts);
static AnyGC* d2c_call0(AnyGC* fn);
static void d2c_mark_scheduler(int flag);
static void d2c_forget_types(AnyGC* obj);
static DVal unbox_val(AnyGC* p);

/* 6 个单一职责子模块（勿单独加入链接行）：
 *   dart2c_platform.c     平台钩子 + 分配器
 *   dart2c_gc.c           标记清除 GC + 精确根 + 异常帧 + 取模
 *   dart2c_collections.c  统一装箱 + DVal + List/Set/Map/Record/DateTime/Duration + 类型测试
 *   dart2c_string.c       字符串池 + 字符串操作 + 数字格式化/解析 + StringBuffer + RegExp
 *   dart2c_async.c        Promise + 微任务/定时调度 + 纤程协程 + 泛型类型名表
 *   dart2c_native.c       宿主原生符号表 */
#include "src/dart2c_platform.c"
#include "src/dart2c_gc.c"
#include "src/dart2c_collections.c"
#include "src/dart2c_string.c"
#include "src/dart2c_async.c"
#include "src/dart2c_native.c"
