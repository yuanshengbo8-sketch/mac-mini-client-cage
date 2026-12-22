#!/bin/bash
# 把 Mac Mini Client Cage（命令名 cage）安装到当前用户名下，并在桌面生成一个双击就能用的应用。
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

# 桌面应用：用系统自带的 osacompile 在本机现场生成，不需要下载任何东西
APP_NAME="Mac Mini Client Cage.app"
if [ -d "$DESKTOP" ]; then
  # 清掉旧版本留下的快捷方式
  rm -f "$DESKTOP/打开保险箱.command" "$DESKTOP/锁上保险箱.command" "$DESKTOP/保险箱浏览器.command"
  rm -rf "$DESKTOP/Cage 保险箱.app" "$DESKTOP/$APP_NAME"
  if osacompile -o "$DESKTOP/$APP_NAME" "$SRC/app/Cage.applescript"; then
    # 换成系统自带的锁图标，让它看起来像个保险箱而不是脚本。换不成也不影响使用。
    ICON="/System/Library/CoreServices/CoreTypes.bundle/Contents/Resources/LockedIcon.icns"
    # 能接收拖放的脚本应用，图标文件叫 droplet.icns；不能接收拖放的叫 applet.icns
    CHANGED=0
    for ICNS in droplet.icns applet.icns; do
      if [ -f "$ICON" ] && [ -f "$DESKTOP/$APP_NAME/Contents/Resources/$ICNS" ]; then
        cp "$ICON" "$DESKTOP/$APP_NAME/Contents/Resources/$ICNS" 2>/dev/null && CHANGED=1
      fi
    done
    if [ "$CHANGED" -eq 1 ]; then
      # 改过应用里的文件后重新做一次本机签名，再碰一下应用让访达刷新图标
      codesign --force --sign - "$DESKTOP/$APP_NAME" >/dev/null 2>&1 || true
      touch "$DESKTOP/$APP_NAME"
    fi
    echo "桌面上多了一个应用：$APP_NAME"
  else
    echo "注意：桌面应用没生成成功，仍然可以在终端里用 cage 命令。" >&2
  fi
fi

echo
echo "下一步："
echo "  双击桌面上的“Mac Mini Client Cage”，按提示设置只有你自己知道的密码。"
echo "  以后把文件或应用拖到这个图标上，就会搬进保险箱；用完双击它，选“上锁保险箱”。"
