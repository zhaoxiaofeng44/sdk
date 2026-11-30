#!/bin/bash
# 把 C 后端生成的程序交叉编译成 Cortex-M3 裸机 ELF（newlib-nano，无操作系统），
# 在 QEMU mps2-an385 上用 semihosting 运行，并与 test/expected 的 tc 期望输出逐字比较。
# 先执行 `dart test/run_all_restorer_tests.dart` 生成 cpp_output/*_verify.c。
#
#   ./test/run_baremetal_tests.sh          # 全部用例
#   ./test/run_baremetal_tests.sh hello    # 只跑名字含 hello 的用例
#   ARM_GCC=/path/to/arm-none-eabi-gcc ./test/run_baremetal_tests.sh
set -u
cd "$(dirname "$0")/.."

if [ -z "${ARM_GCC:-}" ]; then
    for c in .dart_tool/arm-toolchain/*/bin/arm-none-eabi-gcc; do
        [ -x "$c" ] && ARM_GCC="$c"
    done
fi
ARM_GCC="${ARM_GCC:-arm-none-eabi-gcc}"
QEMU="${QEMU:-qemu-system-arm}"
command -v "$ARM_GCC" > /dev/null || { echo "missing $ARM_GCC"; exit 2; }
command -v "$QEMU" > /dev/null || { echo "missing $QEMU"; exit 2; }

OUT=cpp_output/baremetal
mkdir -p "$OUT"
FILTER="${1:-}"
BM=lib/platform/c/baremetal
FLAGS=(-mcpu=cortex-m3 -mthumb -std=gnu11 -Os -w -I lib/platform/c -DD2C_PLATFORM_CUSTOM
    -ffunction-sections -fdata-sections
    --specs=nano.specs --specs=nosys.specs -nostartfiles -T "$BM/mps2_an385.ld"
    -Wl,--gc-sections -u _printf_float)
RUNTIME=(lib/platform/c/dart2c.c "$BM/d2c_platform_semihost.c" "$BM/startup_cortex_m.c")
SIZE="${ARM_GCC%gcc}size"

pass=0
fail=0
report=""
for src in cpp_output/*_verify.c; do
    name=$(basename "$src" _verify.c)
    [ -n "$FILTER" ] && [[ "$name" != *"$FILTER"* ]] && continue
    dart_src="test/$name.dart"
    [ -f "$dart_src" ] || continue
    expected="test/expected/$name.out"
    if [ ! -f "$expected" ]; then
        report+="FAIL $name: missing $expected\n"
        ((fail += 1))
        continue
    fi

    extra=()
    [[ "$name" == native_library* ]] && extra=(test/c_native_host.c)
    if ! "$ARM_GCC" "${FLAGS[@]}" "$src" "${RUNTIME[@]}" ${extra[@]+"${extra[@]}"} -lm \
        -o "$OUT/$name.elf" 2> "$OUT/$name.cc.log"; then
        report+="FAIL $name: compile ($(grep -m1 -E 'error|undefined' "$OUT/$name.cc.log"))\n"
        ((fail += 1))
        continue
    fi
    text=$("$SIZE" "$OUT/$name.elf" 2> /dev/null | awk 'NR == 2 { print $1 + $2 }')
    timeout 120 "$QEMU" -M mps2-an385 -nographic -monitor none -serial none \
        -semihosting-config enable=on,target=native -kernel "$OUT/$name.elf" \
        > "$OUT/$name.actual" 2> "$OUT/$name.stderr"
    code=$?
    if [ $code -eq 0 ] && cmp -s "$expected" "$OUT/$name.actual"; then
        report+="PASS $name (flash ${text} B)\n"
        ((pass += 1))
    else
        first=$(diff "$expected" "$OUT/$name.actual" | grep -m1 -E '^[<>]')
        report+="FAIL $name: exit=$code first-diff: ${first}\n"
        ((fail += 1))
    fi
done

echo -e "$report"
echo "Cortex-M3 bare metal (QEMU mps2-an385): pass $pass / $((pass + fail))"
[ "$fail" -eq 0 ]
