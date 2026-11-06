#!/bin/bash
set -e

cd "$(dirname "$0")"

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
    "shared_runtime"
)

PASS=0
FAIL=0
RESULTS=""
mkdir -p cpp_output/native_runtime
DART_BASELINE=cpp_output/exception_semantics_dart_output.txt
dart test/exception_semantics_test.dart > "$DART_BASELINE"

# 所有用例链接同一份运行库，而不是把运行时源再次编进每个可执行文件。
bash lib/platform/cpp/build_runtime.sh
case "$(uname -s)" in
    Darwin) RT_LIB="$PWD/lib/platform/cpp/.dart2cpp_runtime/libdart2cpp_runtime.dylib" ;;
    *) RT_LIB="$PWD/lib/platform/cpp/.dart2cpp_runtime/libdart2cpp_runtime.so" ;;
esac

for test in "${TESTS[@]}"; do
    echo "=========================================="
    echo "Testing: $test"
    echo "=========================================="
    
    CPP_FILE="cpp_output/${test}_verify.cpp"
    if [ "$test" = "runtime_exception_test" ]; then
        CPP_FILE="test/runtime_exception_test.cpp"
    fi
    BIN_FILE="cpp_output/${test}_verify_run"

    if [ "$test" = "shared_runtime" ]; then
        echo "Compiling two business libraries against one runtime..."
        SHARE_DIR="cpp_output/shared_runtime"
        mkdir -p "$SHARE_DIR"
        BIZ_A="$SHARE_DIR/libbiz_a.dylib"
        BIZ_B="$SHARE_DIR/libbiz_b.dylib"
        SHARED_FLAG=-shared
        if [ "$(uname -s)" = Darwin ]; then
            SHARED_FLAG=-dynamiclib
        else
            BIZ_A="$SHARE_DIR/libbiz_a.so"
            BIZ_B="$SHARE_DIR/libbiz_b.so"
        fi
        BIZ_LINK=(-Wl,-rpath,"$(dirname "$RT_LIB")")
        if [ "$(uname -s)" = Darwin ]; then
            BIZ_A_LINK=("${BIZ_LINK[@]}" -Wl,-install_name,"$PWD/$BIZ_A")
            BIZ_B_LINK=("${BIZ_LINK[@]}" -Wl,-install_name,"$PWD/$BIZ_B")
        else
            BIZ_A_LINK=("${BIZ_LINK[@]}")
            BIZ_B_LINK=("${BIZ_LINK[@]}")
        fi
        if ! clang++ -std=c++17 -fPIC -Wno-c99-designator -I lib/platform/cpp \
            "$SHARED_FLAG" test/shared_runtime_biz_a.cpp "$RT_LIB" -o "$BIZ_A" \
            "${BIZ_A_LINK[@]}"; then
            echo "❌ COMPILE FAILED"
            RESULTS+="❌ $test: COMPILE FAILED\n"
            ((FAIL += 1))
            continue
        fi
        if ! clang++ -std=c++17 -fPIC -Wno-c99-designator -I lib/platform/cpp \
            "$SHARED_FLAG" test/shared_runtime_biz_b.cpp "$RT_LIB" -o "$BIZ_B" \
            "${BIZ_B_LINK[@]}"; then
            echo "❌ COMPILE FAILED"
            RESULTS+="❌ $test: COMPILE FAILED\n"
            ((FAIL += 1))
            continue
        fi
        if ! clang++ -std=c++17 "$PWD/test/shared_runtime_main.cpp" \
            "$PWD/$BIZ_A" "$PWD/$BIZ_B" -o "$BIN_FILE" \
            -Wl,-rpath,"$(dirname "$RT_LIB")" -Wl,-rpath,"$PWD/$SHARE_DIR"; then
            echo "❌ COMPILE FAILED"
            RESULTS+="❌ $test: COMPILE FAILED\n"
            ((FAIL += 1))
            continue
        fi
    else
    # Compile
    echo "Compiling..."
    if ! clang++ -std=c++17 -Wno-c99-designator -I lib/platform/cpp "$CPP_FILE" "$RT_LIB" -o "$BIN_FILE" 2>&1; then
        echo "❌ COMPILE FAILED"
        RESULTS+="❌ $test: COMPILE FAILED\n"
        ((FAIL += 1))
        continue
    fi
    fi
    
    # Run
    echo "Running..."
    if timeout 10 ./"$BIN_FILE" > "cpp_output/${test}_output.txt" 2> "cpp_output/${test}_stderr.txt"; then
        if [ "$test" = "exception_semantics_test" ] && ! cmp -s "$DART_BASELINE" "cpp_output/${test}_output.txt"; then
            diff -u "$DART_BASELINE" "cpp_output/${test}_output.txt" || true
            RESULTS+="FAIL $test: differs from Dart\n"
            ((FAIL += 1))
            continue
        fi
        LINES=$(wc -l < "cpp_output/${test}_output.txt")
        echo "✅ PASS ($LINES lines output)"
        RESULTS+="✅ $test: PASS ($LINES lines)\n"
        ((PASS += 1))
    else
        EXIT_CODE=$?
        echo "❌ RUN FAILED (exit code: $EXIT_CODE)"
        tail -20 "cpp_output/${test}_output.txt" "cpp_output/${test}_stderr.txt"
        if [ "$EXIT_CODE" -eq 137 ]; then
            echo "Process killed; check endpoint security before retrying."
            exit 137
        fi
        RESULTS+="❌ $test: RUN FAILED (exit $EXIT_CODE)\n"
        ((FAIL += 1))
    fi
    echo ""
done

echo "=========================================="
echo "SUMMARY"
echo "=========================================="
echo "Pass: $PASS / ${#TESTS[@]}"
echo "Fail: $FAIL / ${#TESTS[@]}"
echo ""
echo -e "$RESULTS"

[ "$FAIL" -eq 0 ]
