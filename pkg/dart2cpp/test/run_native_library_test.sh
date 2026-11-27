#!/usr/bin/env bash
# 对外库绑定：同一份 Dart 在 VM（dart:ffi）和转译后的 C（宿主符号表）上输出必须一致。
# C 后端不 dlopen 动态库，而是把 test/c_native_host.c（模拟 libdemo/libprobe/
# libecho/libtick 的宿主符号表）与生成程序、运行库一同链接。
set -e
cd "$(dirname "$0")/.."

out_dir=.dart_tool/dart2cpp_tests
mkdir -p "$out_dir"

run_case() {
    local name="$1"
    echo "== $name =="
    dart "test/${name}.dart" > "$out_dir/${name}_dart.out"
    local cpp="$out_dir/${name}_cpp"
    dart tool/convert_dual.dart "test/${name}.dart" "$cpp"
    cc -std=c11 -I lib/platform/c "$cpp"/*.c lib/platform/c/dart2c.c test/c_native_host.c -o "$cpp/$name"
    "$cpp/$name" > "$out_dir/${name}_cpp.out"
    diff -u "$out_dir/${name}_dart.out" "$out_dir/${name}_cpp.out"
    echo "match: $name"
}

run_case native_library_test
run_case native_library_cases_test
echo "native library dart/c match"
