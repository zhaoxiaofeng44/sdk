#!/usr/bin/env bash
# 把本目录的运行时实现打成一份库，供多个业务程序链接。
# 产物写到 OUT_DIR（默认 <本目录>/.dart2cpp_runtime）：
#   libdart2cpp_runtime.a                 静态库（ASan / wasm / 全静态链接）
#   libdart2cpp_runtime.dylib 或 .so      共享库（同一进程里的多个业务共用一份状态）
# 环境变量：CXX、CXXFLAGS、OUT_DIR。
# 增量规则与业务 build.sh 相同：编译器、本脚本、头文件或某个 .cpp 变化才重编。
set -e
runtime_dir="$(cd "$(dirname "$0")" && pwd)"
out_dir="${OUT_DIR:-$runtime_dir/.dart2cpp_runtime}"
mkdir -p "$out_dir"
compiler="$(command -v "${CXX:-clang++}")"
version="$("$compiler" --version)"
case "$(uname -s)" in
    Darwin) shared_name=libdart2cpp_runtime.dylib ;;
    *) shared_name=libdart2cpp_runtime.so ;;
esac
shared="$out_dir/$shared_name"
archive="$out_dir/libdart2cpp_runtime.a"

shopt -s nullglob
sources=("$runtime_dir"/*.cpp)
headers=("$runtime_dir"/*.h)
tmp="$out_dir/tmp.$$"
tmp_archive="$out_dir/tmp.a.$$"
tmp_shared="$out_dir/tmp.shared.$$"
trap 'rm -f -- "$tmp" "$tmp_archive" "$tmp_shared"' EXIT

compiler_stamp="$out_dir/compiler.stamp"
printf '%s\n' "$compiler" "$version" "${CXXFLAGS:-}" > "$tmp"
force=0
if [[ ! -f "$compiler_stamp" || "$compiler" -nt "$compiler_stamp" ]] || ! cmp -s "$tmp" "$compiler_stamp"; then
    mv -f -- "$tmp" "$compiler_stamp"
    force=1
fi

common="$( { cksum "$0"; for header in "${headers[@]}"; do cksum "$header"; done; } | cksum )"

objects=()
rebuilt=0
for source in "${sources[@]}"; do
    object="$out_dir/${source##*/}.o"
    sig="$object.sig"
    objects+=("$object")
    rebuild=$force
    if (( ! rebuild )) && [[ -f "$object" ]]; then
        printf '%s\n' "$common" > "$tmp"
        cksum "$source" >> "$tmp"
        if ! cmp -s "$tmp" "$sig"; then
            rebuild=1
        fi
    fi
    if [[ ! -f "$object" ]]; then
        rebuild=1
    fi
    if (( rebuild )); then
        printf 'Compiling %s\n' "$source"
        if ! "$compiler" -std=c++17 -fPIC ${CXXFLAGS:-} -I "$runtime_dir" -c "$source" -o "$tmp"; then
            rm -f -- "$tmp"
            exit 1
        fi
        mv -f -- "$tmp" "$object"
        printf '%s\n' "$common" > "$tmp"
        cksum "$source" >> "$tmp"
        mv -f -- "$tmp" "$sig"
        rebuilt=1
    fi
done

lib_stamp="$out_dir/library.stamp"
{
    cat "$compiler_stamp"
    printf '%s\n' "$common"
    for source in "${sources[@]}"; do
        cksum "$source"
    done
} > "$tmp"
need=0
if (( rebuilt )); then
    need=1
fi
if [[ ! -f "$archive" || ! -f "$shared" || ! -f "$lib_stamp" ]] || ! cmp -s "$tmp" "$lib_stamp"; then
    need=1
fi
if (( need )); then
    rm -f -- "$tmp_archive" "$tmp_shared"
    ar rcs "$tmp_archive" "${objects[@]}"
    if [[ "$(uname -s)" == Darwin ]]; then
        # shellcheck disable=SC2086
        "$compiler" -dynamiclib -std=c++17 ${CXXFLAGS:-} "${objects[@]}" -o "$tmp_shared" \
            -Wl,-install_name,"$shared"
    else
        # shellcheck disable=SC2086
        "$compiler" -shared -std=c++17 ${CXXFLAGS:-} "${objects[@]}" -ldl -o "$tmp_shared" \
            -Wl,-soname,"$shared_name"
    fi
    mv -f -- "$tmp_archive" "$archive"
    mv -f -- "$tmp_shared" "$shared"
    mv -f -- "$tmp" "$lib_stamp"
fi
