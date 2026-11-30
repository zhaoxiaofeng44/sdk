#!/usr/bin/env bash
# 对外库绑定：tc 只通过转 C 运行。宿主符号表由 test/c_native_host.c 提供，
# 输出对照 test/expected，不在 Dart VM 上执行同一份源码。
set -e
cd "$(dirname "$0")/.."

out_dir=.dart_tool/dart2cpp_tests
mkdir -p "$out_dir"

run_case() {
    local name="$1"
    echo "== $name =="
    local cpp="$out_dir/${name}_cpp"
    rm -rf "$cpp"
    dart tool/tc.dart "test/${name}.dart" "$cpp"
    cc -std=c11 -I lib/platform/c "$cpp"/*.c lib/platform/c/dart2c.c test/c_native_host.c -o "$cpp/$name"
    "$cpp/$name" > "$out_dir/${name}_cpp.out"
    diff -u "test/expected/${name}.out" "$out_dir/${name}_cpp.out"
    echo "match: $name"
}

run_case native_library_test
run_case native_library_cases_test
echo "native library tc/c match"
