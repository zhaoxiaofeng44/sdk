#!/bin/bash
# ============================================================================
# run_wasm_tests.sh — Dart → C++ → WASM 端到端测试套件（wasm3 运行库宿主）
# ============================================================================
# 链路：生成代码 cpp_output/*_verify.cpp + 运行时 lib/platform/cpp/*.cpp
#       → em++ 编译为 standalone wasm → wasm3 宿主（tool/wasm3_host.c +
#         third_party/wasm3）加载运行 → 输出与原生 C++ 基线逐字节对照
# 前置：
#   - brew install emscripten（emcc 在 PATH）
#   - clang（编译 wasm3 宿主，无需 node）
# flags 说明：
#   -fwasm-exceptions             — 原生 wasm 异常
#   -sWASM_LEGACY_EXCEPTIONS=0    — 关键：最终版 EH 编码（tag + try_table），
#                                   关掉后系统库也以该编码重建；wasm3 仅支持
#                                   最终版 EH，legacy try/catch 无法解析
#   -sSTANDALONE_WASM=1           — 产 WASI 模块（_start 入口），由宿主
#                                   提供 wasi_snapshot_preview1 导入
#   -sALLOW_MEMORY_GROWTH=1       — GC 堆按需增长
# wasm3 来源：github.com/wasm3/wasm3 master（deeaca9, 2026-09-14），
# 异常处理支持于 2026-08 合入（PR #580），brew 发布版 0.9.0 不含。
# ============================================================================
set -u

cd "$(dirname "$0")/.."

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
    "multi_iface_test"
    "exception_semantics_test"
    "runtime_exception_test"
)

# wasm 无法链接宿主上的 libdart2cpp_runtime，这里把同一批运行时源
# 编成一份 wasm 静态库，各用例只链接它、不再重复编译。
RT_CPP=(
    lib/platform/cpp/dart2cpp_platform.cpp
    lib/platform/cpp/dart2cpp_string.cpp
    lib/platform/cpp/dart2cpp_gc.cpp
    lib/platform/cpp/dart2cpp_async.cpp
    lib/platform/cpp/dart2cpp_box.cpp
    lib/platform/cpp/dart2cpp_print.cpp
    lib/platform/cpp/dart2cpp_string_ops.cpp
    lib/platform/cpp/dart2cpp_datetime.cpp
    lib/platform/cpp/dart2cpp_native.cpp
)

W3_SRC=third_party/wasm3/source
HOST_BIN=cpp_output/wasm3_host

EMCC_COMPILE_FLAGS=(
    -std=c++17
    -Wno-c99-designator
    -fwasm-exceptions
    -sWASM_LEGACY_EXCEPTIONS=0
)
EMCC_FLAGS=(
    "${EMCC_COMPILE_FLAGS[@]}"
    -sALLOW_MEMORY_GROWTH=1
    -sSTANDALONE_WASM=1
)

OUT=cpp_output/wasm
mkdir -p "$OUT"
DART_BASELINE="$OUT/exception_semantics_dart_output.txt"
dart test/exception_semantics_test.dart > "$DART_BASELINE" || exit 1

if ! command -v em++ > /dev/null 2>&1; then
    echo "❌ 未找到 em++，请先安装：brew install emscripten"
    exit 1
fi

if ! command -v cc > /dev/null 2>&1; then
    echo "❌ 未找到 cc，编译 wasm3 宿主需要 C 编译器"
    exit 1
fi

W3_C_SRC=()
for source in "$W3_SRC"/*.c; do
    [ "$source" = "$W3_SRC/m3_api_uvwasi.c" ] || W3_C_SRC+=("$source")
done
REBUILD_HOST=0
for source in tool/wasm3_host.c "$W3_SRC"/*.[ch]; do
    if [ ! -x "$HOST_BIN" ] || [ "$HOST_BIN" -ot "$source" ]; then
        REBUILD_HOST=1
        break
    fi
done
if [ "$REBUILD_HOST" -eq 1 ]; then
    echo "Building wasm3 host..."
    cc -O2 -std=c11 -Dd_m3HasWASI -Dd_m3RecordBacktraces=1 -I "$W3_SRC" "${W3_C_SRC[@]}" tool/wasm3_host.c -o "$HOST_BIN" || exit 1
fi

em++ "${EMCC_FLAGS[@]}" -O1 test/wasm3_exception_test.cpp -o "$OUT/wasm3_exception_test.wasm" || exit 1
if { timeout 30 "$HOST_BIN" "$OUT/wasm3_exception_test.wasm" &&
     timeout 30 "$HOST_BIN" "$OUT/wasm3_exception_test.wasm" nested; } > "$OUT/wasm3_exception_test_output.txt" 2>&1; then
    echo "PASS: wasm3 exception lifecycle"
else
    echo "FAIL: wasm3 exception lifecycle"
    tail -20 "$OUT/wasm3_exception_test_output.txt"
    exit 1
fi

RT_OBJECTS=()
mkdir -p "$OUT/runtime"
for source in "${RT_CPP[@]}"; do
    object="$OUT/runtime/$(basename "${source%.cpp}").o"
    em++ "${EMCC_COMPILE_FLAGS[@]}" -I lib/platform/cpp -c "$source" -o "$object" || exit 1
    RT_OBJECTS+=("$object")
done
RT_LIB="$OUT/runtime/libdart2cpp_runtime.a"
if command -v emar > /dev/null 2>&1; then
    emar rcs "$RT_LIB" "${RT_OBJECTS[@]}"
else
    ar rcs "$RT_LIB" "${RT_OBJECTS[@]}"
fi

PASS=0
FAIL=0
RESULTS=""

for test in "${TESTS[@]}"; do
    echo "=========================================="
    echo "Testing: $test (wasm3)"
    echo "=========================================="

    CPP_FILE="cpp_output/${test}_verify.cpp"
    if [ "$test" = "runtime_exception_test" ]; then
        CPP_FILE="test/runtime_exception_test.cpp"
    fi
    WASM_FILE="$OUT/${test}.wasm"
    WASM_OUT="$OUT/${test}_output.txt"
    BASELINE="cpp_output/${test}_output.txt"

    # Compile
    echo "Compiling (emcc)..."
    if ! em++ "${EMCC_FLAGS[@]}" -I lib/platform/cpp "$CPP_FILE" \
        -Wl,--whole-archive "$RT_LIB" -Wl,--no-whole-archive \
        -o "$WASM_FILE" 2> "$OUT/${test}_compile.log"; then
        echo "❌ COMPILE FAILED"
        tail -20 "$OUT/${test}_compile.log"
        RESULTS+="❌ $test: COMPILE FAILED\n"
        ((FAIL++))
        continue
    fi

    # Run under wasm3 host
    echo "Running (wasm3)..."
    if timeout 120 "$HOST_BIN" "$WASM_FILE" > "$WASM_OUT" 2> "$OUT/${test}_stderr.txt"; then
        if [ "$test" = "exception_semantics_test" ] && ! cmp -s "$DART_BASELINE" "$WASM_OUT"; then
            diff -u "$DART_BASELINE" "$WASM_OUT"
            RESULTS+="FAIL $test: differs from Dart\n"
            ((FAIL++))
            continue
        fi
        LINES=$(wc -l < "$WASM_OUT")
        # 与原生 C++ 基线对照
        if cmp -s "$BASELINE" "$WASM_OUT"; then
            echo "✅ PASS ($LINES lines, 输出与原生一致)"
            RESULTS+="✅ $test: PASS (与原生输出一致)\n"
        else
            echo "⚠️  RUN OK ($LINES lines) 但输出与原生基线有差异："
            diff "$BASELINE" "$WASM_OUT" | head -10
            RESULTS+="⚠️  $test: RUN OK 但输出差异\n"
            ((FAIL++))
            continue
        fi
        ((PASS++))
    else
        EXIT_CODE=$?
        echo "RUN FAILED (exit code: $EXIT_CODE)"
        tail -20 "$WASM_OUT" "$OUT/${test}_stderr.txt"
        if [ "$EXIT_CODE" -eq 137 ]; then
            echo "Process killed; check endpoint security before retrying."
            exit 137
        fi
        RESULTS+="FAIL $test: RUN FAILED (exit $EXIT_CODE)\n"
        ((FAIL++))
    fi
    echo ""
done

echo "=========================================="
echo "SUMMARY (wasm3)"
echo "=========================================="
echo "Pass: $PASS / ${#TESTS[@]}"
echo "Fail: $FAIL / ${#TESTS[@]}"
echo ""
echo -e "$RESULTS"

[ "$FAIL" -eq 0 ]
