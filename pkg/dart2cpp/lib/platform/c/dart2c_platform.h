/* dart2c_platform.h — 平台接口：分配、输出、时间、退出。
 * 只由 dart2c.h 包含，顺序不能调。 */
/* ── 平台接口 ──
 * 运行库只通过这六个函数接触操作系统。dart2c.c 默认用 libc 实现；
 * 嵌入式工程编译 dart2c.c 时定义 D2C_PLATFORM_CUSTOM，自己提供这六个函数
 * （例如接到 RTOS 堆、UART、RTC）。其余只用到 string.h / snprintf / strtod。 */
void* d2c_malloc(size_t n);
void* d2c_realloc(void* p, size_t n);
void d2c_free(void* p);
/* stream: 1 = 标准输出（print），2 = 诊断输出（未捕获异常、GC 报告）。 */
void d2c_platform_write(int stream, const char* s, size_t n);
/* 墙钟微秒（DateTime.now）。没有 RTC 时返回单调计数也可以。 */
int64_t d2c_platform_time_us(void);
D2C_NORETURN void d2c_platform_exit(int code);
