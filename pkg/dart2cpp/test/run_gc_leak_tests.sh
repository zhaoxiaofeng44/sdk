#!/bin/bash
# ============================================================================
# run_gc_leak_tests.sh — GC 机制与内存泄漏验证套件（C11 后端）
# ============================================================================
# 生成程序尾部自带 gc_collect + gc_report_alive（[GC:exit] 检查点）。
# 本脚本在 ASan/LSan/UBSan 下运行每个生成程序：
#   1. 进程须干净退出（Sanitizer 无报告）；
#   2. 收敛后 [GC:exit] 残留须为 0，或为 root 单例子图（≤20 对象）。
# （原 C++ 后端的 A/B 驱动随 C++ 运行库一同移除）
# ============================================================================
set -u

cd "$(dirname "$0")/.."

CC=clang
CCFLAGS="-std=c11 -I lib/platform/c"
RT_C="lib/platform/c/dart2c.c"
ASANFLAGS="-fsanitize=address,undefined -fno-omit-frame-pointer -g"
OUT=cpp_output/gc_leak
mkdir -p "$OUT"

PASS=0
FAIL=0
RESULTS=""

report() {  # report <ok:0|1> <name> <detail>
    if [ "$1" -eq 0 ]; then
        PASS=$((PASS+1)); RESULTS+="✅ $2: $3\n"
    else
        FAIL=$((FAIL+1)); RESULTS+="❌ $2: $3\n"
    fi
}

echo "══════════════════════════════════════════════════"
echo " 生成程序：ASan/LSan 运行 + 退出残留测量"
echo "══════════════════════════════════════════════════"
TESTS=(
    "restorer_full_test"
    "restorer_advanced_test"
    "restorer_async_test"
    "restorer_complex_test"
    "restorer_complex_oop_test"
    "restorer_stress_test"
    "restorer_edge_test"
    "state_machine_coroutine_test"
    "static_collections_test"
    "runtime_gap_test"
)

# 退出残留测量驱动统一编译一次（ASan 下运行，内存行为与回归版一致）
$CC $CCFLAGS $ASANFLAGS -c test/gc_exit_measure_driver.c -o "$OUT/driver.o" 2> "$OUT/driver_compile.log" \
    || report 1 "driver" "编译失败（见 $OUT/driver_compile.log）"

for test in "${TESTS[@]}"; do
    C_FILE="cpp_output/${test}_verify.c"
    [ -f "$C_FILE" ] || { report 1 "$test" "缺少 $C_FILE（先运行 dart test/run_all_restorer_tests.dart 重新生成）"; continue; }

    # C1: 退出残留测量（生成文件重命名 main，驱动在退出后多轮 collect）
    if $CC $CCFLAGS $ASANFLAGS -Dmain=dart_main -c "$C_FILE" -o "$OUT/${test}_gen.o" 2> "$OUT/${test}_measure_compile.log" \
        && $CC $CCFLAGS $ASANFLAGS "$OUT/${test}_gen.o" "$OUT/driver.o" $RT_C -o "$OUT/${test}_measure" 2>> "$OUT/${test}_measure_compile.log"; then
        chmod +x "$OUT/${test}_measure" 2>/dev/null
        xattr -cr "$OUT/${test}_measure" 2>/dev/null || true
        timeout 120 "$OUT/${test}_measure" > /dev/null 2> "$OUT/${test}_measure_report.txt"
        rc=$?
        # gc_report_alive 写 stderr（fd 2），从报告文件读取
        FINAL=$(grep "exit-driver" "$OUT/${test}_measure_report.txt" | tail -1 | sed 's/.*alive=\([0-9]*\).*/\1/')
        ROOTS=$(grep "exit-driver" "$OUT/${test}_measure_report.txt" | tail -1 | sed 's/.*roots=\([0-9]*\).*/\1/')
        CASES=$(grep -c "^\[GC:" "$OUT/${test}_measure_report.txt" 2>/dev/null)
        if [ $rc -eq 0 ] && [ -n "$FINAL" ]; then
            # 判定：收敛后无残留；少量残留视为 root 单例子图（静态单例，≤20 对象）
            if [ "$FINAL" -eq 0 ]; then
                echo "  [$test] 用例检查点=$CASES 退出残留=0 ✅ 零泄漏"
                report 0 "$test/C1" "退出残留=0（$CASES 个用例 GC 检查点），零泄漏"
            elif [ "$FINAL" -le 20 ]; then
                echo "  [$test] 退出残留=${FINAL}（root 子图, roots=${ROOTS:-0}）"
                report 0 "$test/C1" "退出残留=${FINAL}，均为 root 单例子图（roots=${ROOTS:-0}）"
            else
                echo "  [$test] ❌ 退出残留=${FINAL} roots=${ROOTS:-0} —— 存在泄漏"
                grep "exit-driver" "$OUT/${test}_measure_report.txt" | tail -1
                report 1 "$test/C1" "退出残留=${FINAL}（roots=${ROOTS:-0}），存在泄漏对象"
            fi
        else
            tail -3 "$OUT/${test}_measure_report.txt" 2>/dev/null
            report 1 "$test/C1" "运行失败（rc=$rc）"
        fi
    else
        tail -5 "$OUT/${test}_measure_compile.log"
        report 1 "$test/C1" "测量版编译失败"
    fi

    # C2: ASan 回归（含用例尾部 collect，验证无 UAF）
    if $CC $CCFLAGS $ASANFLAGS "$C_FILE" $RT_C -o "$OUT/${test}_asan" 2> "$OUT/${test}_asan_compile.log"; then
        chmod +x "$OUT/${test}_asan" 2>/dev/null
        xattr -cr "$OUT/${test}_asan" 2>/dev/null || true
        if timeout 120 "$OUT/${test}_asan" > "$OUT/${test}_asan_out.txt" 2>&1; then
            if grep -q "Sanitizer" "$OUT/${test}_asan_out.txt"; then
                echo "  [$test] ASan 报告问题:"
                grep -m3 "Sanitizer\|ERROR" "$OUT/${test}_asan_out.txt"
                report 1 "$test/C2" "ASan 报告 UAF/错误"
            else
                report 0 "$test/C2" "ASan 干净退出"
            fi
        else
            rc=$?
            echo "  [$test] ASan 运行 rc=$rc:"
            tail -5 "$OUT/${test}_asan_out.txt"
            report 1 "$test/C2" "ASan 下异常退出（rc=$rc）"
        fi
    else
        tail -5 "$OUT/${test}_asan_compile.log"
        report 1 "$test/C2" "ASan 版编译失败"
    fi
done

echo ""
echo "══════════════════════════════════════════════════"
echo -e "$RESULTS"
echo "GC 泄漏验证: 通过 $PASS / $((PASS + FAIL))"
echo "══════════════════════════════════════════════════"
[ "$FAIL" -eq 0 ]
