#define DART2C_INTERNAL
#include "dart2c.h"

/* 运行库收成一个翻译单元，ClassInfo 用 static const。 */
#define D2C_CONST static const

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdarg.h>
#include <float.h>

/* 这些文件不是独立翻译单元。static 辅助函数跨文件可见，是因为它们
 * 被收进同一个编译单元。不要把 src 下的文件单独加进链接行。 */
#include "src/dart2c_platform.c"
#include "src/dart2c_string.c"
#include "src/dart2c_gc.c"
#include "src/dart2c_collections.c"
#include "src/dart2c_lib.c"
#include "src/dart2c_native.c"
#include "src/dart2c_support.c"
