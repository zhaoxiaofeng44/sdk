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
#
# 已知上游缺陷：wasm3 EH 在「async 事件循环内抛异常、外层存在多层
# try_table 帧」的场景下展开异常（native 栈上残留多个未展开的
# __cxa_throw 帧，最终 OOB 陷阱）；同一 wasm 在 node/V8 下输出正确。
# 受影响用例列入 KNOWN_FAILING，上游修复 EH 展开后移出。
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

# 见文件头「已知上游缺陷」
KNOWN_FAILING=("restorer_edge_test")

is_known_failing() {
    local t
    for t in "${KNOWN_FAILING[@]}"; do
        [ "$t" = "$1" ] && return 0
    done
    return 1
}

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

W3_SRC=third_party/wasm3/source
HOST_BIN=cpp_output/wasm3_host

EMCC_FLAGS=(
    -std=c++17
    -Wno-c99-designator
    -fwasm-exceptions
    -sWASM_LEGACY_EXCEPTIONS=0
    -sALLOW_MEMORY_GROWTH=1
    -sSTANDALONE_WASM=1
)

OUT=cpp_output/wasm
mkdir -p "$OUT"

if ! command -v em++ > /dev/null 2>&1; then
    echo "❌ 未找到 em++，请先安装：brew install emscripten"
    exit 1
fi

if ! command -v cc > /dev/null 2>&1; then
    echo "❌ 未找到 cc，编译 wasm3 宿主需要 C 编译器"
    exit 1
fi

# 构建 wasm3 宿主（源码或宿主有更新时重建）
W3_C_SRC=$(ls "$W3_SRC"/*.c | grep -v m3_api_uvwasi)
if [ "$HOST_BIN" -ot tool/wasm3_host.c ] || [ "$HOST_BIN" -ot "$W3_SRC/m3_compile.c" ] || [ ! -x "$HOST_BIN" ]; then
    echo "Building wasm3 host..."
    cc -O2 -std=c11 -Dd_m3HasWASI -Dd_m3RecordBacktraces=1 -I "$W3_SRC" $W3_C_SRC tool/wasm3_host.c -o "$HOST_BIN" || exit 1
fi

PASS=0
FAIL=0
KNOWN=0
RESULTS=""

for test in "${TESTS[@]}"; do
    echo "=========================================="
    echo "Testing: $test (wasm3)"
    echo "=========================================="

    CPP_FILE="cpp_output/${test}_verify.cpp"
    WASM_FILE="$OUT/${test}.wasm"
    WASM_OUT="$OUT/${test}_output.txt"
    BASELINE="cpp_output/${test}_output.txt"

    # Compile
    echo "Compiling (emcc)..."
    if ! em++ "${EMCC_FLAGS[@]}" -I lib/platform/cpp "${RT_CPP[@]}" "$CPP_FILE" -o "$WASM_FILE" 2> "$OUT/${test}_compile.log"; then
        echo "❌ COMPILE FAILED"
        tail -20 "$OUT/${test}_compile.log"
        RESULTS+="❌ $test: COMPILE FAILED\n"
        ((FAIL++))
        continue
    fi

    # Run under wasm3 host
    echo "Running (wasm3)..."
    if timeout 120 "$HOST_BIN" "$WASM_FILE" > "$WASM_OUT" 2>&1; then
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
        if is_known_failing "$test"; then
            echo "⚠️  KNOWN ISSUE (上游 wasm3 EH 缺陷, exit $EXIT_CODE)"
            tail -3 "$WASM_OUT"
            RESULTS+="⚠️  $test: 已知上游 wasm3 EH 缺陷\n"
            ((KNOWN++))
        else
            echo "❌ RUN FAILED (exit code: $EXIT_CODE)"
            tail -20 "$WASM_OUT"
            RESULTS+="❌ $test: RUN FAILED (exit $EXIT_CODE)\n"
            ((FAIL++))
        fi
    fi
    echo ""
done

echo "=========================================="
echo "SUMMARY (wasm3)"
echo "=========================================="
echo "Pass: $PASS / ${#TESTS[@]} (known issues: $KNOWN)"
echo "Fail: $FAIL / ${#TESTS[@]}"
echo ""
echo -e "$RESULTS"
