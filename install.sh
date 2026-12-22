#!/bin/bash
# 把 cage 安装到当前用户名下，并在桌面放三个双击就能用的快捷方式。
# 请用买家自己的 macOS 账号运行，不需要管理员权限。

set -eu

[ "$(uname -s)" = "Darwin" ] || { echo "错误：只能在 macOS 上安装。" >&2; exit 1; }

SRC=$(cd "$(dirname "$0")" && pwd -P)
BIN="$HOME/.local/bin"
DESKTOP="$HOME/Desktop"

mkdir -p "$BIN"
cp "$SRC/cage" "$BIN/cage"
chmod 755 "$BIN/cage"
echo "已安装：$BIN/cage"

# 让终端里可以直接敲 cage
PROFILE="$HOME/.zshrc"
LINE='export PATH="$HOME/.local/bin:$PATH"'
if ! grep -qF "$LINE" "$PROFILE" 2>/dev/null; then
  printf '\n# cage\n%s\n' "$LINE" >> "$PROFILE"
  echo "已把 $BIN 加进 PATH（新开的终端窗口生效）。"
fi

make_shortcut() {
  # $1 文件名  $2 要执行的 cage 子命令
  local file="$DESKTOP/$1.command"
  cat > "$file" <<EOF
#!/bin/bash
"\$HOME/.local/bin/cage" $2
echo
read -n 1 -s -r -p "按任意键关闭这个窗口"
EOF
  chmod 755 "$file"
}

if [ -d "$DESKTOP" ]; then
  make_shortcut "打开保险箱" "open"
  make_shortcut "锁上保险箱" "close"
  make_shortcut "保险箱浏览器" "browser"
  echo "桌面上多了三个快捷方式：打开保险箱、锁上保险箱、保险箱浏览器。"
fi

echo
echo "下一步："
echo "  1. 新开一个终端窗口"
echo "  2. 运行 cage audit    看看这台电脑的体检结果"
echo "  3. 运行 cage init     创建保险箱并设置只有你知道的密码"
