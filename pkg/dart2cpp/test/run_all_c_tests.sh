#!/bin/bash
# 运行 C 后端生成的程序，并与 test/expected 里的 tc 期望输出逐字比较。
# 先执行 `dart test/run_all_restorer_tests.dart` 生成 cpp_output/*_verify.c。
# tc 程序不在 Dart VM 上执行。
#
#   ./test/run_all_c_tests.sh            # 全部用例
#   ./test/run_all_c_tests.sh hello      # 只跑名字含 hello 的用例
#   SANITIZE=0 ./test/run_all_c_tests.sh # 不开 ASan/UBSan
set -u
cd "$(dirname "$0")/.."

OUT=cpp_output/c_run
mkdir -p "$OUT"
FILTER="${1:-}"
CC="${CC:-clang}"
FLAGS=(-std=gnu11 -w -g -O1 -I lib/platform/c)
if [ "${SANITIZE:-1}" = 1 ]; then
    FLAGS+=(-fsanitize=address,undefined -fno-omit-frame-pointer -fno-sanitize-recover=undefined)
fi
export ASAN_OPTIONS=detect_leaks=0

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
    if ! "$CC" "${FLAGS[@]}" "$src" lib/platform/c/dart2c.c ${extra[@]+"${extra[@]}"} -o "$OUT/$name" 2> "$OUT/$name.cc.log"; then
        report+="FAIL $name: compile ($(head -1 "$OUT/$name.cc.log"))\n"
        ((fail += 1))
        continue
    fi
    (cd "$OUT" && timeout 30 "./$name" > "$name.actual" 2> "$name.stderr")
    code=$?
    if [ $code -eq 0 ] && cmp -s "$expected" "$OUT/$name.actual"; then
        report+="PASS $name\n"
        ((pass += 1))
    else
        first=$(diff "$expected" "$OUT/$name.actual" | grep -m1 -E '^[<>]')
        report+="FAIL $name: exit=$code first-diff: ${first}\n"
        ((fail += 1))
    fi
done

echo -e "$report"
echo "C runtime: pass $pass / $((pass + fail))"
[ "$fail" -eq 0 ]
