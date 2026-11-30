#!/usr/bin/env bash
# #line 把断点映射回 .tc，lldb 能在源码行停下。lint 把分析器结果映射回 .tc。
set -e
cd "$(dirname "$0")/.."

out=.dart_tool/dart2cpp_tests/tc_debug_hello
rm -rf "$out"
dart tool/tc.dart sample/src/hello.tc "$out"
hello=$(cd sample/src && pwd)/hello.tc
if ! grep -F "#line 18 \"$hello\"" "$out/hello.c" >/dev/null; then
  echo "生成的 C 没有 hello.tc:18 的 #line"
  grep '#line ' "$out/hello.c" | head
  exit 1
fi
if ! grep -F "#line 12 \"$hello\"" "$out/hello.c" >/dev/null; then
  echo "生成的 C 没有 hello.tc:12 的 #line"
  exit 1
fi
bash "$out/build.sh"
lldb --batch \
  -o "breakpoint set --file hello.tc --line 18" \
  -o "run" \
  -o "frame info" \
  -o "quit" \
  -- "$out/hello" > "$out/lldb.txt" 2>&1
if ! grep -E 'stop reason = breakpoint|hello\.tc:18' "$out/lldb.txt" >/dev/null; then
  echo "lldb 没有在 hello.tc:18 停下"
  cat "$out/lldb.txt"
  exit 1
fi
echo "breakpoint: hello.tc:18"

lint=$(dart tool/tc_lint.dart test/tc_lint/bad.tc || true)
echo "$lint" | grep -F 'test/tc_lint/bad.tc' >/dev/null
echo "$lint" | grep -F 'UNDEFINED_IDENTIFIER' >/dev/null
echo "$lint"
ok=$(dart tool/tc_lint.dart sample/src/hello.tc)
if echo "$ok" | grep -F 'ERROR|' >/dev/null; then
  echo "hello.tc 不应有 ERROR"
  echo "$ok"
  exit 1
fi
echo "lint: bad.tc reported, hello.tc clean"
