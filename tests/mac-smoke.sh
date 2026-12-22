#!/bin/bash
# 真机冒烟测试：只在 macOS 上跑，用真的 hdiutil、ditto、ps、codesign、osacompile。
#
# 唯一的假命令是 osascript 和 open：对话框没法无人值守地去点，所以由假的 osascript
# 按预先排好的回答应答。它同时把每个对话框的脚本交给真的 osacompile 编译一遍，
# 这样 AppleScript 写错了也能查出来。
#
# GitHub 的 Mac 测试机每次推送后自动跑它；也可以在自己的 Mac 上手动跑：
#   bash tests/mac-smoke.sh
# 它用一个临时的主目录，不碰你真正的保险箱，跑完自己清理。
#
# 测不到的：对话框实际长什么样、ChatGPT 和 Claude 的数据是不是真的改存进了保险箱。

set -u
[ "$(uname -s)" = "Darwin" ] || { echo "只能在 macOS 上运行。"; exit 1; }

ROOT=$(cd "$(dirname "$0")/.." && pwd -P)
REAL_HOME="$HOME"
# 放在真实主目录下面：路径里没有符号链接，和买家实际使用时一样
BASE="$REAL_HOME/cage-smoke.$$"
SHOME="$BASE/home"
STUB="$BASE/stub"
STATE="$BASE/state"
IMG="$SHOME/Cage.sparsebundle"
MNT="$SHOME/Cage"
mkdir -p "$SHOME/Desktop" "$STUB" "$STATE" "$BASE/other"

cleanup() {
  hdiutil detach "$MNT" -force >/dev/null 2>&1
  hdiutil detach "$BASE/other" -force >/dev/null 2>&1
  [ -n "${TAILPID:-}" ] && kill "$TAILPID" 2>/dev/null
  rm -rf "$BASE"
}
trap cleanup EXIT

cat > "$STUB/osascript" <<EOF
#!/bin/bash
STATE="$STATE"
all="\$*"
echo "dialog \$all" | tr '\n' ' ' >> "\$STATE/dialogs"; echo >> "\$STATE/dialogs"
script=()
pos=()
while [ "\$#" -gt 0 ]; do
  if [ "\$1" = "-e" ]; then script+=(-e "\$2"); shift 2; else pos+=("\$1"); shift; fi
done
# 用真的 osacompile 检查这段 AppleScript 的语法
if ! /usr/bin/osacompile -o "\$STATE/check.scpt" "\${script[@]}" 2>"\$STATE/compile-err"; then
  {
    echo "AppleScript 编译失败："
    sed 's/^/  /' "\$STATE/compile-err"
    printf '  | %s\n' "\${script[@]}"
  } >> "\$STATE/stub-errors"
fi
case "\$all" in
  *"display notification"*) exit 0 ;;
esac
[ -s "\$STATE/answers" ] || exit 1
line=\$(head -n 1 "\$STATE/answers")
tail -n +2 "\$STATE/answers" > "\$STATE/answers.tmp"; mv "\$STATE/answers.tmp" "\$STATE/answers"
[ "\$line" = "CANCEL" ] && exit 1
case "\$all" in
  *"text items of"*)
    case "|\${pos[1]}|" in
      *"|\$line|"*) : ;;
      *) echo "回答“\${line}”不在选项里：\${pos[1]}" >> "\$STATE/stub-errors"; exit 1 ;;
    esac
    ;;
esac
printf '%s\n' "\$line"
EOF

cat > "$STUB/open" <<EOF
#!/bin/bash
echo "open \$*" >> "$STATE/calls"
exit 0
EOF
chmod +x "$STUB/osascript" "$STUB/open"

# 除了上面两个，其余全用系统自带的真命令
sed "s|^PATH=.*|PATH=\"$STUB:/usr/bin:/bin:/usr/sbin:/sbin\"|" "$ROOT/cage" > "$BASE/cage"
chmod +x "$BASE/cage"
CAGE="$BASE/cage"
export HOME="$SHOME"

PASS=0
FAIL=0
check() {
  local name="$1"; shift
  if "$@" >/dev/null 2>&1; then
    PASS=$((PASS + 1)); echo "  通过  $name"
  else
    FAIL=$((FAIL + 1)); echo "  失败  $name"
  fi
}
refute() {
  local name="$1"; shift
  if "$@" >/dev/null 2>&1; then
    FAIL=$((FAIL + 1)); echo "  失败  $name"
  else
    PASS=$((PASS + 1)); echo "  通过  $name"
  fi
}
note() { echo "  说明  $*"; }
out_has() { printf '%s' "$1" | grep -qF -- "$2"; }
answers() { printf '%s\n' "$@" > "$STATE/answers"; : > "$STATE/dialogs"; }
dialog_has() { grep -qF -- "$1" "$STATE/dialogs"; }
mounted() { mount | grep -qF " on $MNT ("; }

PW1="smoke-pass-one"
PW2="smoke-pass-two"
MARK="cage-smoke-marker-7f3a91c2"

echo "系统：$(sw_vers -productName) $(sw_vers -productVersion)，$(uname -m)，$(/bin/bash --version | head -n 1)"

echo "== 1. 创建保险箱 =="
answers "开始设置" "$PW1" "$PW1" "好"
"$CAGE" gui
check  "映像已创建" test -d "$IMG"
check  "保险箱挂在 ~/Cage" mounted
check  "目录权限是 700" test "$(stat -f %Lp "$MNT")" = "700"
check  "建好了 Documents" test -d "$MNT/Documents"
check  "回答都用完了（对话框数量对得上）" test ! -s "$STATE/answers"
refute "密码没有写进配置文件" grep -rqF "$PW1" "$SHOME/.config"

echo "== 2. 上锁后读不到 =="
echo "$MARK" > "$MNT/Documents/note.txt"
check  "上锁成功" "$CAGE" close
refute "已卸载" mounted
refute "上锁后看不到文件" test -e "$MNT/Documents/note.txt"
refute "映像文件里搜不到明文" grep -rqaF "$MARK" "$IMG"
# 映像挂着的时候系统不让查，所以锁上以后再问系统它是不是加密的
enc=$(hdiutil isencrypted "$IMG" 2>&1)
printf '%s\n' "$enc" | sed 's/^/      /'
check  "系统确认映像是加密的" out_has "$enc" "encrypted: YES"
# 加密算法：这条命令不报，换一条带密码的命令问。问不出来就只作说明，不算失败
# （创建时用的参数是 -encryption AES-256，系统不接受这个参数的话创建那一步就失败了）。
info=$(printf '%s' "$PW1" | hdiutil imageinfo -stdinpass "$IMG" 2>&1 | grep -iE 'encrypt|aes|cipher')
if out_has "$info" "256"; then
  check  "系统报告的加密算法是 AES-256" out_has "$info" "256"
else
  note "系统没有直接报告密钥长度，它关于加密的说法是："
  printf '%s\n' "$info" | sed 's/^/         /' | head -n 8
fi

echo "== 3. 解锁：先输错再输对 =="
answers "definitely-wrong" "$PW1" "CANCEL"
"$CAGE" gui
check  "输对后打开" mounted
check  "文件还在" grep -qF "$MARK" "$MNT/Documents/note.txt"
check  "输错时有提示" dialog_has "密码不对"
if dialog_has "系统的说法"; then
  note "输错密码时系统的原话没被认成“密码错误”，界面显示的是："
  grep -F "系统的说法" "$STATE/dialogs" | sed 's/.*系统的说法：/         /' | cut -c1-200
else
  note "输错密码时界面显示“密码不对，请再输一次”。"
fi

echo "== 4. 拖放搬进去 =="
mkdir -p "$SHOME/Desktop/项目 A/sub"
echo one > "$SHOME/Desktop/项目 A/sub/1.txt"
echo two > "$SHOME/Desktop/报告 (终稿).txt"
answers "搬进去" "好"
"$CAGE" gui-drop "$SHOME/Desktop/项目 A" "$SHOME/Desktop/报告 (终稿).txt"
check  "文件夹进了保险箱" test -f "$MNT/Documents/项目 A/sub/1.txt"
check  "文件进了保险箱" test -f "$MNT/Documents/报告 (终稿).txt"
refute "原处的文件夹已删除" test -e "$SHOME/Desktop/项目 A"
refute "原处的文件已删除" test -e "$SHOME/Desktop/报告 (终稿).txt"
check  "报告了 2 个" dialog_has "已放进保险箱：2 个"
answers "搬进去" "好"
"$CAGE" gui-drop "$IMG"
check  "拒绝搬保险箱文件本身" test -d "$IMG"

echo "== 5. 有程序占用时上锁 =="
tail -f "$MNT/Documents/note.txt" >/dev/null 2>&1 &
TAILPID=$!
disown "$TAILPID" 2>/dev/null
sleep 1
out=$("$CAGE" close 2>&1); rc=$?
check  "普通上锁失败" test "$rc" -ne 0
check  "没有关掉占用的程序" kill -0 "$TAILPID"
check  "报出是哪个程序" out_has "$out" "tail"
check  "仍然是打开状态" mounted
check  "强制上锁成功" "$CAGE" close --force
sleep 1
refute "占用的程序已被关掉" kill -0 "$TAILPID"
refute "已卸载" mounted
TAILPID=""

echo "== 6. 改密码 =="
answers "$PW1" "设置：修改密码" "上锁并继续" "$PW1" "$PW2" "$PW2" "好"
"$CAGE" gui
check  "提示密码已修改" dialog_has "密码已修改"
answers "$PW1" "CANCEL"
"$CAGE" gui
refute "旧密码打不开了" mounted
answers "$PW2" "CANCEL"
"$CAGE" gui
check  "新密码能打开" mounted
check  "文件还在" grep -qF "$MARK" "$MNT/Documents/note.txt"
"$CAGE" close >/dev/null

echo "== 7. 映像已经在别处打开 =="
if printf '%s' "$PW2" | hdiutil attach "$IMG" -stdinpass -nobrowse -mountpoint "$BASE/other" >/dev/null 2>&1; then
  answers "$PW2" "好"
  "$CAGE" gui
  refute "没有被当成打开成功" mounted
  refute "没有留下没加密的 ~/Cage 文件夹" test -d "$MNT"
  check  "界面提示了“已经在别处打开”" dialog_has "别处打开"
  hdiutil detach "$BASE/other" >/dev/null 2>&1
  answers "$PW2" "CANCEL"
  "$CAGE" gui
  check  "推出之后恢复正常" mounted
else
  FAIL=$((FAIL + 1)); echo "  失败  没能在别处挂载映像，这一节没测"
fi

echo "== 8. 沙盒应用识别 =="
is_mounted_now=0; mounted && is_mounted_now=1
if [ "$is_mounted_now" -eq 1 ] && [ -d /System/Applications/Calculator.app ]; then
  out=$("$CAGE" run /System/Applications/Calculator.app 2>&1)
  check  "认出计算器是沙盒应用，不启动" out_has "$out" "沙盒应用"
else
  note "跳过：保险箱没开或找不到计算器。"
fi

echo "== 9. 体检 =="
out=$("$CAGE" audit 2>&1); rc=$?
check  "体检能跑完" test "$rc" -eq 0
check  "有结论" out_has "$out" "体检完毕"
printf '%s\n' "$out" | sed 's/^/      /'

echo "== 10. 空闲时间 =="
idle=$(ioreg -c IOHIDSystem 2>/dev/null | awk '/HIDIdleTime/ { print $NF; exit }')
if [ -n "$idle" ]; then
  note "读到了键盘鼠标空闲时间：$((idle / 1000000000)) 秒。"
else
  note "这台机器读不到键盘鼠标空闲时间（测试机没有键盘鼠标时属正常）。"
fi

echo "== 11. 安装脚本和桌面应用 =="
"$CAGE" close --force >/dev/null 2>&1
out=$(/bin/bash "$ROOT/install.sh" 2>&1); rc=$?
printf '%s\n' "$out" | sed 's/^/      /'
APP="$SHOME/Desktop/Mac Mini Client Cage.app"
check  "安装脚本成功" test "$rc" -eq 0
check  "装好了 cage 命令" test -x "$SHOME/.local/bin/cage"
check  "桌面应用已生成（AppleScript 能编译）" test -d "$APP"
ls "$APP/Contents/MacOS" "$APP/Contents/Resources" 2>&1 | sed 's/^/      /'
check  "应用里有可执行文件" sh -c "test -x '$APP/Contents/MacOS/droplet' || test -x '$APP/Contents/MacOS/applet'"
ICON="/System/Library/CoreServices/CoreTypes.bundle/Contents/Resources/LockedIcon.icns"
if [ -f "$ICON" ]; then
  check  "图标换成了锁" sh -c "cmp -s '$ICON' '$APP/Contents/Resources/droplet.icns' || cmp -s '$ICON' '$APP/Contents/Resources/applet.icns'"
else
  note "这个系统版本没有自带的锁图标文件，应用用的是默认图标。"
fi
if codesign --verify "$APP" >/dev/null 2>&1; then
  note "桌面应用的签名校验通过。"
else
  note "桌面应用的签名校验没通过：$(codesign --verify "$APP" 2>&1 | head -n 1)"
fi
check  "装好的脚本语法正确" /bin/bash -n "$SHOME/.local/bin/cage"

echo "== 12. 删除保险箱 =="
check  "输入 DELETE 后删除" sh -c "echo DELETE | '$CAGE' destroy"
refute "映像已删除" test -e "$IMG"

echo "== 对话框脚本 =="
refute "所有对话框的 AppleScript 都能编译，回答都对得上" test -s "$STATE/stub-errors"
[ -s "$STATE/stub-errors" ] && sed 's/^/    /' "$STATE/stub-errors"

echo
echo "通过 $PASS 项，失败 $FAIL 项"
[ "$FAIL" -eq 0 ]
