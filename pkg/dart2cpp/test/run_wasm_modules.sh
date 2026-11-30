#!/usr/bin/env bash
# 运行库一份 wasm（C 生成，可缓存），每个业务库由 Dart 直接出一份 wasm。
# 对照同一份 Dart 在 dart run 下的标准输出。
set -euo pipefail
cd "$(dirname "$0")/.."

src=test/wasm_modules/entry.dart
wasm_out=cpp_output/wasm_modules
rm -rf "$wasm_out"
mkdir -p "$wasm_out"

HOME="$PWD/.dart_tool/home" DART_SUPPRESS_ANALYTICS=true \
  dart tool/tc.dart "$src" "$wasm_out" --wasm

HOME="$PWD/.dart_tool/home" DART_SUPPRESS_ANALYTICS=true \
  dart run "$src" > "$wasm_out.expect"

host="$wasm_out/wasm3_host"
modules=()
while IFS= read -r line; do
  [[ -n "$line" ]] && modules+=("$line")
done < "$wasm_out/modules.txt"
"$host" "${modules[@]}" > "$wasm_out/actual.out"
if cmp -s "$wasm_out.expect" "$wasm_out/actual.out"; then
  echo "PASS wasm modules"
  cat "$wasm_out/actual.out"
else
  echo "FAIL wasm modules" >&2
  diff -u "$wasm_out.expect" "$wasm_out/actual.out" >&2 || true
  exit 1
fi
