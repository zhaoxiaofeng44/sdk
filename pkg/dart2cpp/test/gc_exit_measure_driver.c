/* gc_exit_measure_driver.c — 退出时 GC 残留测量驱动（C11）。
 *
 * 生成程序以 -Dmain=dart_main 编译，本驱动提供真正的 main：
 * 先跑完用例（其间自带 [GC:...] 检查点），再连续多轮 gc_collect()
 * 并用 gc_report_alive 报告存活对象数，验证收敛后无残留。
 */
#include "dart2c.h"
#include <stdio.h>

extern int dart_main(void);

int main(void) {
    setvbuf(stdout, NULL, _IONBF, 0);
    dart_main();
    for (int round = 1; round <= 3; round++) {
        gc_collect();
        gc_report_alive("exit-driver");
    }
    return 0;
}
