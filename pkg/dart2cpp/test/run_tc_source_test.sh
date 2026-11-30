#!/usr/bin/env bash
# tc 源码只通过转 C 运行：.tc 入口、相对 .tc import，输出对照 test/expected。
set -e
cd "$(dirname "$0")/.."

run_case() {
    local name="$1"
    local src="$2"
    local expected="$3"
    echo "== $name =="
    local out=".dart_tool/dart2cpp_tests/tc_${name}"
    rm -rf "$out"
    dart tool/tc.dart "$src" "$out"
    bash "$out/build.sh"
    "$out/$name" > "$out/actual"
    diff -u "$expected" "$out/actual"
    echo "match: $name"
}

run_case hello sample/src/hello.tc test/expected/tc_hello.out
run_case entry test/tc_src/entry.tc test/expected/tc_import.out
echo "tc sources match"
