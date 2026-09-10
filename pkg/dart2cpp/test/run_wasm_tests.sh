#!/bin/bash
# ============================================================================
# run_wasm_tests.sh — Dart → C++ → WASM 端到端测试套件
# ============================================================================
# 链路：生成代码 cpp_output/*_verify.cpp + 运行时 lib/platform/cpp/*.cpp
#       → em++ 编译为 wasm → node 运行 → 输出与原生 C++ 基线逐字节对照
# 前置：
#   - brew install emscripten（emcc 在 PATH）
#   - node（运行 wasm 的 JS 胶水）
# flags 说明：
#   -fexceptions              — wasm 原生异常（wasm EH，node 22+ 原生支持）
#   -sALLOW_MEMORY_GROWTH=1   — GC 堆按需增长
#   -sEXIT_RUNTIME=1          — main 返回后执行 atexit/flush（保证输出完整）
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
)

# 运行时实现（h/cpp 拆分后冷代码在 .cpp，与原生链接点一致）
RT_CPP=(
    lib/platform/cpp/dart2cpp_platform.cpp
    lib/platform/cpp/dart2cpp_gc.cpp
    lib/platform/cpp/dart2cpp_async.cpp
    lib/platform/cpp/dart2cpp_box.cpp
    lib/platform/cpp/dart2cpp_print.cpp
    lib/platform/cpp/dart2cpp_string_ops.cpp
    lib/platform/cpp/dart2cpp_datetime.cpp
)

EMCC_FLAGS=(
    -std=c++17
    -Wno-c99-designator
    -fexceptions
    -sALLOW_MEMORY_GROWTH=1
    -sEXIT_RUNTIME=1
)

OUT=cpp_output/wasm
mkdir -p "$OUT"

if ! command -v em++ > /dev/null 2>&1; then
    echo "❌ 未找到 em++，请先安装：brew install emscripten"
    exit 1
fi

PASS=0
FAIL=0
RESULTS=""

for test in "${TESTS[@]}"; do
    echo "=========================================="
    echo "Testing: $test (wasm)"
    echo "=========================================="

    CPP_FILE="cpp_output/${test}_verify.cpp"
    JS_FILE="$OUT/${test}.js"
    WASM_OUT="$OUT/${test}_output.txt"
    BASELINE="cpp_output/${test}_output.txt"

    # Compile
    echo "Compiling (emcc)..."
    if ! em++ "${EMCC_FLAGS[@]}" -I lib/platform/cpp "${RT_CPP[@]}" "$CPP_FILE" -o "$JS_FILE" 2> "$OUT/${test}_compile.log"; then
        echo "❌ COMPILE FAILED"
        tail -20 "$OUT/${test}_compile.log"
        RESULTS+="❌ $test: COMPILE FAILED\n"
        ((FAIL++))
        continue
    fi

    # Run
    echo "Running (node)..."
    if timeout 120 node "$JS_FILE" > "$WASM_OUT" 2>&1; then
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
        echo "❌ RUN FAILED (exit code: $EXIT_CODE)"
        tail -20 "$WASM_OUT"
        RESULTS+="❌ $test: RUN FAILED (exit $EXIT_CODE)\n"
        ((FAIL++))
    fi
    echo ""
done

echo "=========================================="
echo "SUMMARY (wasm)"
echo "=========================================="
echo "Pass: $PASS / ${#TESTS[@]}"
echo "Fail: $FAIL / ${#TESTS[@]}"
echo ""
echo -e "$RESULTS"
