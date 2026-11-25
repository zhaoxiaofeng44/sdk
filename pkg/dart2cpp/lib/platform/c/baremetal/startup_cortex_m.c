/* Cortex-M 最小启动：向量表 + 复位入口（搬 .data、清 .bss、调 main）。
 * C 程序没有全局构造函数，因此不调用 __libc_init_array。 */
#include "dart2c.h"

#include <string.h>

extern char __data_start__[], __data_end__[], __data_load__[];
extern char __bss_start__[], __bss_end__[], __stack_top[];

int main(void);

D2C_NORETURN void Reset_Handler(void);
void Reset_Handler(void) {
    memcpy(__data_start__, __data_load__, (size_t)(__data_end__ - __data_start__));
    memset(__bss_start__, 0, (size_t)(__bss_end__ - __bss_start__));
    d2c_platform_exit(main());
}

static void fault_handler(void) {
    static const char msg[] = "d2c: hard fault\n";
    d2c_platform_write(2, msg, sizeof msg - 1);
    d2c_platform_exit(134);
}

typedef union {
    const void* sp;
    void (*handler)(void);
} d2c_vector;

__attribute__((section(".isr_vector"), used)) const d2c_vector d2c_vectors[16] = {
    {.sp = __stack_top},          {.handler = Reset_Handler},  {.handler = fault_handler},
    {.handler = fault_handler},   {.handler = fault_handler},  {.handler = fault_handler},
    {.handler = fault_handler},   {.sp = NULL},                {.sp = NULL},
    {.sp = NULL},                 {.sp = NULL},                {.handler = fault_handler},
    {.handler = fault_handler},   {.sp = NULL},                {.handler = fault_handler},
    {.handler = fault_handler},
};
