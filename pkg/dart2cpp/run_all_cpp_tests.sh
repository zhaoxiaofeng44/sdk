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
)

PASS=0
FAIL=0
RESULTS=""
mkdir -p cpp_output/native_runtime
DART_BASELINE=cpp_output/exception_semantics_dart_output.txt
dart test/exception_semantics_test.dart > "$DART_BASELINE"

# 每轮只编译一次运行时，避免各用例重复编译同一批实现。
RT_CPP=(
    lib/platform/cpp/dart2cpp_platform.cpp
    lib/platform/cpp/dart2cpp_gc.cpp
    lib/platform/cpp/dart2cpp_async.cpp
    lib/platform/cpp/dart2cpp_box.cpp
    lib/platform/cpp/dart2cpp_print.cpp
    lib/platform/cpp/dart2cpp_string_ops.cpp
    lib/platform/cpp/dart2cpp_datetime.cpp
)
RT_OBJECTS=()
for source in "${RT_CPP[@]}"; do
    object="cpp_output/native_runtime/$(basename "${source%.cpp}").o"
    clang++ -std=c++17 -Wno-c99-designator -I lib/platform/cpp -c "$source" -o "$object"
    RT_OBJECTS+=("$object")
done

for test in "${TESTS[@]}"; do
    echo "=========================================="
    echo "Testing: $test"
    echo "=========================================="
    
    CPP_FILE="cpp_output/${test}_verify.cpp"
    if [ "$test" = "runtime_exception_test" ]; then
        CPP_FILE="test/runtime_exception_test.cpp"
    fi
    BIN_FILE="cpp_output/${test}_verify_run"
    
    # Compile
    echo "Compiling..."
    if ! clang++ -std=c++17 -Wno-c99-designator -I lib/platform/cpp "${RT_OBJECTS[@]}" "$CPP_FILE" -o "$BIN_FILE" 2>&1; then
        echo "❌ COMPILE FAILED"
        RESULTS+="❌ $test: COMPILE FAILED\n"
        ((FAIL += 1))
        continue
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
