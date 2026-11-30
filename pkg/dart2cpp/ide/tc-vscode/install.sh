#!/bin/bash
# 把 ide/tc-vscode 装进 Cursor（以及本机的 VS Code，如果 code 命令存在）。
# 装完后要在命令面板执行 Developer: Reload Window，当前窗口才会加载插件。
set -euo pipefail
ROOT="$(cd "$(dirname "$0")" && pwd)"
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
chmod +x "$ROOT/bin/tc-debug"

mkdir -p "$STAGE/extension"
cp "$ROOT/package.json" "$ROOT/language-configuration.json" "$STAGE/extension/"
cp -R "$ROOT/src" "$ROOT/syntaxes" "$ROOT/bin" "$STAGE/extension/"
chmod +x "$STAGE/extension/bin/tc-debug"

cat > "$STAGE/[Content_Types].xml" <<'EOF'
<?xml version="1.0" encoding="utf-8"?>
<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
  <Default Extension=".json" ContentType="application/json"/>
  <Default Extension=".js" ContentType="application/javascript"/>
  <Default Extension=".vsixmanifest" ContentType="text/xml"/>
</Types>
EOF

cat > "$STAGE/extension.vsixmanifest" <<'EOF'
<?xml version="1.0" encoding="utf-8"?>
<PackageManifest Version="2.0.0" xmlns="http://schemas.microsoft.com/developer/vsx-schema/2011">
  <Metadata>
    <Identity Language="en-US" Id="tc-lang" Version="0.1.0" Publisher="tc"/>
    <DisplayName>tc</DisplayName>
    <Description>tc language support and lldb debugger.</Description>
  </Metadata>
  <Installation>
    <InstallationTarget Id="Microsoft.VisualStudio.Code"/>
  </Installation>
  <Dependencies/>
  <Assets>
    <Asset Type="Microsoft.VisualStudio.Code.Manifest" Path="extension/package.json" Addressable="true"/>
  </Assets>
</PackageManifest>
EOF

VSIX="$STAGE/tc-lang-0.1.0.vsix"
(cd "$STAGE" && zip -qr -X "$VSIX" "[Content_Types].xml" extension.vsixmanifest extension)

copy_into() {
  local root="$1"
  local dest="$root/tc.tc-lang-0.1.0"
  mkdir -p "$root"
  rm -rf "$dest"
  mkdir -p "$dest"
  cp "$ROOT/package.json" "$ROOT/language-configuration.json" "$dest/"
  cp -R "$ROOT/src" "$ROOT/syntaxes" "$ROOT/bin" "$dest/"
  chmod +x "$dest/bin/tc-debug"
  echo "copied to $dest"
}

install_into() {
  local cli="$1"
  local extroot="$2"
  echo "install via $cli"
  if "$cli" --install-extension "$VSIX" --force; then
    return 0
  fi
  echo "编辑器正在运行，改用目录安装"
  copy_into "$extroot"
}

# 旧的软链接安装不会带上完整的扩展元数据，编辑器扫到了也不会当正式插件启用。
for dest in \
  "$HOME/.cursor/extensions/tc.tc-lang-0.1.0" \
  "$HOME/.vscode/extensions/tc.tc-lang-0.1.0"
do
  if [ -L "$dest" ]; then
    rm -f "$dest"
  fi
done

CURSOR="/Applications/Cursor.app/Contents/Resources/app/bin/cursor"
if [ -x "$CURSOR" ]; then
  install_into "$CURSOR" "$HOME/.cursor/extensions"
fi
if command -v code >/dev/null 2>&1; then
  install_into "$(command -v code)" "$HOME/.vscode/extensions"
fi

echo "已安装 tc.tc-lang。请在命令面板执行 Developer: Reload Window。"
