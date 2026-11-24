#!/usr/bin/env bash
# 对外库绑定：同一份 Dart 在 VM（dart:ffi）和转译后的 C++（dlopen）上输出必须一致。
set -e
cd "$(dirname "$0")/.."

out_dir=.dart_tool/dart2cpp_tests
mkdir -p "$out_dir"

build_lib() {
    local src="$1"
    local dest="$2"
    case "$(uname -s)" in
        Darwin) cc -I lib/platform/cpp -dynamiclib -o "$dest" "$src" ;;
        *) cc -I lib/platform/cpp -shared -fPIC -o "$dest" "$src" ;;
    esac
}

build_lib test/native_ext/demo.c "$out_dir/libdemo.dylib"
build_lib test/native_ext/probe.c "$out_dir/libprobe.dylib"
build_lib test/native_ext/echo.c "$out_dir/libecho.dylib"
build_lib test/native_ext/tick.c "$out_dir/libtick.dylib"

run_case() {
    local name="$1"
    echo "== $name =="
    dart "test/${name}.dart" > "$out_dir/${name}_dart.out"
    local cpp="$out_dir/${name}_cpp"
    dart tool/convert_dual.dart "test/${name}.dart" "$cpp"
    bash "$cpp/build.sh"
    "$cpp/$name" > "$out_dir/${name}_cpp.out"
    diff -u "$out_dir/${name}_dart.out" "$out_dir/${name}_cpp.out"
    echo "match: $name"
}

run_case native_library_test
run_case native_library_cases_test
echo "native library dart/cpp match"
