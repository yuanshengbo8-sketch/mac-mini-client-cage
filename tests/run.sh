#!/bin/bash
# 在非 macOS 机器上用假的系统命令跑一遍 cage 的流程。
# 只能验证脚本自己的逻辑；真正的加密、挂载必须在 Mac 上实测。

set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd -P)
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

export HOME="$TMP/home"
STUB="$TMP/stub"
STATE="$TMP/state"
mkdir -p "$HOME/Desktop" "$STUB" "$STATE"

stub() { cat > "$STUB/$1"; chmod +x "$STUB/$1"; }

stub uname <<'EOF'
#!/bin/bash
echo Darwin
EOF

stub hdiutil <<EOF
#!/bin/bash
STATE="$STATE"
echo "hdiutil \$*" >> "\$STATE/calls"
has() { case " \$ARGS " in *" \$1 "*) return 0;; esac; return 1; }
ARGS="\$*"
case "\$1" in
  create)
    if has -stdinpass; then cat > "\$STATE/password"; fi
    for last; do :; done
    mkdir -p "\$last"
    ;;
  attach)
    if [ -f "\$STATE/attach-busy" ]; then echo "hdiutil: attach failed - Resource busy" >&2; exit 1; fi
    if [ -f "\$STATE/attach-broken" ]; then echo "hdiutil: attach failed - image not recognized" >&2; exit 1; fi
    if [ -f "\$STATE/wrong-password" ]; then echo "hdiutil: attach failed - Authentication error" >&2; exit 1; fi
    if has -stdinpass; then
      if [ "\$(cat)" != "\$(cat "\$STATE/password")" ]; then echo "hdiutil: attach failed - Authentication error" >&2; exit 1; fi
    fi
    # 映像已经在别处打开：真的 hdiutil 可能什么都不做也返回成功
    [ -f "\$STATE/attach-elsewhere" ] && exit 0
    mp=""
    while [ "\$#" -gt 0 ]; do
      [ "\$1" = "-mountpoint" ] && mp="\$2"
      shift
    done
    mkdir -p "\$mp"
    # 把上次"锁进去"的内容还原出来
    if [ -d "\$STATE/volume" ]; then cp -R "\$STATE/volume/." "\$mp/"; fi
    echo "\$mp" > "\$STATE/mounted"
    ;;
  detach)
    [ -f "\$STATE/busy" ] && [ "\$3" != "-force" ] && exit 1
    mp=\$(cat "\$STATE/mounted")
    rm -rf "\$STATE/volume"; mkdir -p "\$STATE/volume"
    cp -R "\$mp/." "\$STATE/volume/" 2>/dev/null
    rm -rf "\$mp"; mkdir -p "\$mp"
    rm -f "\$STATE/mounted"
    ;;
  chpass)
    if has -oldstdinpass; then
      IFS= read -r -d '' old
      IFS= read -r -d '' new
      [ "\$old" = "\$(cat "\$STATE/password")" ] || exit 1
      printf '%s' "\$new" > "\$STATE/password"
    fi
    ;;
esac
exit 0
EOF

stub mount <<EOF
#!/bin/bash
if [ -f "$STATE/mounted" ]; then
  echo "/dev/disk9s1 on \$(cat "$STATE/mounted") (apfs, local, nodev, nosuid, nobrowse)"
fi
EOF

stub ioreg <<EOF
#!/bin/bash
echo '    | |   "HIDIdleTime" = '\$(cat "$STATE/idle-ns" 2>/dev/null || echo 0)
EOF

stub ditto <<EOF
#!/bin/bash
[ -f "$STATE/ditto-fail" ] && exit 1
EOF
cat >> "$STUB/ditto" <<'EOF'
if [ -d "$1" ]; then
  mkdir -p "$2" && cp -R "$1/." "$2/"
else
  cp "$1" "$2"
fi
EOF

# 假的对话框：每调用一次，从 answers 里取走一行当作用户的回答。
# 一行 CANCEL 表示用户点了取消；没有回答可取时也当作取消，避免死循环。
# 回答必须是对话框给出的按钮或选项之一，否则记进 stub-errors：说明测试和界面对不上。
stub osascript <<EOF
#!/bin/bash
STATE="$STATE"
all="\$*"
echo "dialog \$all" | tr '\n' ' ' >> "\$STATE/dialogs"; echo >> "\$STATE/dialogs"
case "\$all" in
  *"display notification"*) exit 0 ;;
esac
pos=()
while [ "\$#" -gt 0 ]; do
  if [ "\$1" = "-e" ]; then shift 2; else pos+=("\$1"); shift; fi
done
case "\$all" in
  *"display dialog"*"text items of"*|*"text items of"*"display dialog"*)
    case "|\${pos[1]}|" in
      *"|\${pos[2]}|"*) : ;;
      *) echo "默认按钮“\${pos[2]}”不在按钮里：\${pos[1]}" >> "\$STATE/stub-errors" ;;
    esac
    n=\$(printf '%s' "\${pos[1]}" | tr -cd '|' | wc -c)
    [ "\$n" -le 2 ] || echo "按钮超过 3 个：\${pos[1]}" >> "\$STATE/stub-errors"
    ;;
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

stub defaults <<EOF
#!/bin/bash
# 假应用可以在 Contents 里放 id / exe 文件来指定自己的标识和可执行文件名
d=\$(dirname "\$2")
case "\$*" in
  *"Contents/Info CFBundleIdentifier")
    if [ -f "\$d/id" ]; then cat "\$d/id"; else cat "$STATE/bundle-id" 2>/dev/null || echo com.openai.codex; fi ;;
  *"Contents/Info CFBundleExecutable")
    if [ -f "\$d/exe" ]; then cat "\$d/exe"; else echo ChatGPT; fi ;;
  *) exit 1 ;;
esac
EOF

stub pgrep <<EOF
#!/bin/bash
case "\$*" in
  "-x claude") [ -f "$STATE/claude-cli-running" ] && exit 0 ;;
esac
exit 1
EOF

# 假的进程表：每行“PID 命令行”，有哪些进程由状态文件决定。
# ps-extra 里可以放真实的 PID，进程结束后自动从表里消失。
stub ps <<EOF
#!/bin/bash
STATE="$STATE"
lines=""
add() { lines="\$lines\$1
"; }
[ -f "\$STATE/chatgpt-running" ] && add "4001 /Applications/ChatGPT.app/Contents/MacOS/ChatGPT"
[ -f "\$STATE/claude-running" ] && add "4002 /Applications/Claude.app/Contents/MacOS/Claude"
[ -f "\$STATE/busy-app" ] && add "4003 \$(cat "\$STATE/busy-app")"
if [ -f "\$STATE/ps-extra" ]; then
  while read -r pid rest; do
    kill -0 "\$pid" 2>/dev/null && add "\$pid \$rest"
  done < "\$STATE/ps-extra"
fi
case "\$*" in
  *"pid=,command="*) printf '%s' "\$lines" ;;
  *"command="*) printf '%s' "\$lines" | sed 's/^[0-9]* //' ;;
esac
exit 0
EOF

stub codesign <<EOF
#!/bin/bash
for a; do
  case "\$a" in
    *Boxed.app) echo '<plist><dict><key>com.apple.security.app-sandbox</key><true/></dict></plist>' ;;
  esac
done
exit 0
EOF

for name in open launchctl; do
  stub "$name" <<EOF
#!/bin/bash
echo "$name \$*" >> "$STATE/calls"
exit 0
EOF
done

stub launchctl <<EOF
#!/bin/bash
echo "launchctl \$*" >> "$STATE/calls"
[ "\$1" = "bootstrap" ] && [ -f "$STATE/launchctl-fail" ] && exit 1
exit 0
EOF

# 让脚本先找到假命令
sed "s|^PATH=.*|PATH=\"$STUB:\$PATH\"|" "$ROOT/cage" > "$TMP/cage"
chmod +x "$TMP/cage"
CAGE="$TMP/cage"

PASS=0
FAIL=0
check() {
  # $1 说明，其余是要成立的命令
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
out_has() { printf '%s' "$1" | grep -qF "$2"; }

echo "== 还没创建时 =="
refute "open 在没有保险箱时报错" "$CAGE" open
check  "status 能运行" "$CAGE" status
check  "help 能运行" "$CAGE" help
refute "未知命令报错" "$CAGE" nonsense

echo "== init =="
refute "容量写法不对时拒绝" "$CAGE" init 50
check  "init 成功" "$CAGE" init 10g
check  "映像已创建" test -d "$HOME/Cage.sparsebundle"
check  "用了 AES-256 加密" grep -q -- "-encryption AES-256" "$STATE/calls"
check  "没有把密码交给命令行参数" sh -c "! grep -qiE 'stdinpass|passphrase' '$STATE/calls'"
check  "init 后是打开状态" test -f "$STATE/mounted"
check  "建好了 Documents" test -d "$HOME/Cage/Documents"
check  "写了配置文件" test -f "$HOME/.config/cage/config"
refute "重复 init 被拒绝" "$CAGE" init 10g

echo "== close / open =="
echo secret > "$HOME/Cage/Documents/note.txt"
check  "close 成功" "$CAGE" close
refute "上锁后看不到文件" test -e "$HOME/Cage/Documents/note.txt"
refute "上锁后挂载目录被清理" test -d "$HOME/Cage"
out=$("$CAGE" status)
check  "status 显示已上锁" out_has "$out" "已上锁"
check  "锁着时再 close 不报错" "$CAGE" close
touch "$STATE/wrong-password"
refute "密码错误时 open 失败" "$CAGE" open
refute "密码错误后不留挂载目录" test -d "$HOME/Cage"
rm "$STATE/wrong-password"
check  "open 成功" "$CAGE" open
check  "文件还在" test -f "$HOME/Cage/Documents/note.txt"
check  "重复 open 不报错" "$CAGE" open

echo "== 占用时上锁 =="
touch "$STATE/busy"
refute "被占用时普通 close 失败" "$CAGE" close
check  "仍然是打开状态" test -f "$STATE/mounted"
check  "close --force 成功" "$CAGE" close --force
"$CAGE" open >/dev/null
sleep 300 &
SP=$!
echo "$SP $HOME/Cage/Applications/Editor.app/Contents/MacOS/Editor --flag" > "$STATE/ps-extra"
out=$("$CAGE" close 2>&1)
check  "普通上锁不关别人的程序" kill -0 "$SP"
check  "报出是哪个程序在占用" out_has "$out" "Editor"
check  "没锁成，仍然是打开状态" test -f "$STATE/mounted"
check  "close --force 成功" "$CAGE" close --force
refute "强制上锁关掉了占用的程序" kill -0 "$SP"
wait "$SP" 2>/dev/null
rm -f "$STATE/ps-extra"
rm "$STATE/busy"

echo "== 挂载点被占用 =="
mkdir -p "$HOME/Cage"; echo x > "$HOME/Cage/stray"
refute "挂载点非空时 open 拒绝" "$CAGE" open
rm -rf "$HOME/Cage"

echo "== 映像已经在别处打开 =="
touch "$STATE/attach-elsewhere"
out=$("$CAGE" open 2>&1); rc=$?
check  "open 报失败" test "$rc" -ne 0
check  "说明了原因" out_has "$out" "别处打开"
refute "不留下没加密的空文件夹" test -d "$HOME/Cage"
rm "$STATE/attach-elsewhere"

echo "== 锁着时的保护 =="
refute "锁着时 browser 拒绝" "$CAGE" browser
refute "锁着时 adopt 拒绝" "$CAGE" adopt "$HOME/Desktop"
check  "锁着时 passwd 可用" "$CAGE" passwd

echo "== adopt / release =="
"$CAGE" open >/dev/null
mkdir -p "$HOME/Stuff/sub"; echo data > "$HOME/Stuff/sub/a.txt"
refute "adopt 不存在的路径被拒绝" "$CAGE" adopt "$HOME/nope"
refute "adopt 主目录以外被拒绝" "$CAGE" adopt "$TMP/stub"
refute "adopt 保险箱自己被拒绝" "$CAGE" adopt "$HOME/Cage/Documents"
refute "adopt 保险箱文件本身被拒绝" "$CAGE" adopt "$HOME/Cage.sparsebundle"
check  "保险箱文件还在" test -d "$HOME/Cage.sparsebundle"
check  "adopt 成功" "$CAGE" adopt "$HOME/Stuff"
check  "数据进了保险箱" test -f "$HOME/Cage/Adopted/Stuff/sub/a.txt"
if [ -L "$HOME/Stuff" ]; then
  check  "原位置变成链接" test -L "$HOME/Stuff"
  refute "重复 adopt 被拒绝" "$CAGE" adopt "$HOME/Stuff"
  check  "release 成功" "$CAGE" release "$HOME/Stuff"
  check  "数据搬回原位" test -f "$HOME/Stuff/sub/a.txt"
  refute "保险箱里的副本已删" test -e "$HOME/Cage/Adopted/Stuff"
else
  echo "  跳过  这个系统建不了真正的符号链接，链接相关的 5 项没测"
fi
refute "打开时 passwd 拒绝" "$CAGE" passwd

echo "== browser =="
mkdir -p "$HOME/Cage/Applications/Google Chrome.app"
check  "browser 启动" "$CAGE" browser
check  "资料目录在保险箱里" grep -qF -- "--user-data-dir=$HOME/Cage/Profiles/Chrome" "$STATE/calls"
check  "优先用保险箱里的 Chrome" grep -qF "open -na $HOME/Cage/Applications/Google Chrome.app" "$STATE/calls"

echo "== autolock =="
refute "少于 5 分钟被拒绝" "$CAGE" autolock 2
refute "非数字被拒绝" "$CAGE" autolock abc
check  "autolock 10 成功" "$CAGE" autolock 10
check  "生成了定时任务" test -f "$HOME/Library/LaunchAgents/com.cage.autolock.plist"
check  "定时任务指向 watchdog" grep -q "<string>watchdog</string>" "$HOME/Library/LaunchAgents/com.cage.autolock.plist"
echo 60000000000 > "$STATE/idle-ns"      # 空闲 1 分钟
"$CAGE" watchdog
check  "空闲不够时不上锁" test -f "$STATE/mounted"
echo 700000000000 > "$STATE/idle-ns"     # 空闲 11 分钟多
"$CAGE" watchdog
refute "空闲超时后自动上锁" test -f "$STATE/mounted"
check  "autolock off 成功" "$CAGE" autolock off
refute "定时任务已删除" test -f "$HOME/Library/LaunchAgents/com.cage.autolock.plist"
"$CAGE" open >/dev/null
"$CAGE" watchdog
check  "关闭自动上锁后 watchdog 不动" test -f "$STATE/mounted"

echo "== destroy =="
refute "打开时 destroy 拒绝" sh -c "echo DELETE | '$CAGE' destroy"
"$CAGE" close >/dev/null
refute "输错确认词时取消" sh -c "echo yes | '$CAGE' destroy"
check  "取消后映像还在" test -d "$HOME/Cage.sparsebundle"
check  "输入 DELETE 后删除" sh -c "echo DELETE | '$CAGE' destroy"
refute "映像已删除" test -e "$HOME/Cage.sparsebundle"

answers() { printf '%s\n' "$@" > "$STATE/answers"; : > "$STATE/dialogs"; }
dialog_has() { grep -qF "$1" "$STATE/dialogs"; }
left() { [ ! -s "$STATE/answers" ]; }

echo "== 图形界面：第一次设置 =="
answers "CANCEL"
"$CAGE" gui
refute "说明页点取消就不创建" test -e "$HOME/Cage.sparsebundle"
answers "开始设置" "short" "好" "correct horse" "different one" "好" "correct horse" "correct horse" "好"
check  "设置流程走完" "$CAGE" gui
check  "太短的密码被挡回" dialog_has "密码太短"
check  "两次不一致被挡回" dialog_has "两次输入的不一样"
check  "对话框的回答都用完了" left
check  "映像已创建" test -d "$HOME/Cage.sparsebundle"
check  "创建时密码走的是标准输入" grep -q -- "create .*-stdinpass" "$STATE/calls"
check  "密码没有出现在任何命令行参数里" sh -c "! grep -q 'correct horse' '$STATE/calls'"
check  "密码没有写进配置文件" sh -c "! grep -rq 'correct horse' '$HOME/.config' '$HOME/Library' 2>/dev/null"
check  "设置完是打开状态" test -f "$STATE/mounted"
check  "建好了 Documents" test -d "$HOME/Cage/Documents"

echo "== 图形界面：上锁和解锁 =="
answers "CANCEL"
check  "菜单里点关闭" "$CAGE" gui
check  "关闭菜单不会上锁" test -f "$STATE/mounted"
answers "上锁保险箱" "好"
check  "菜单里选上锁" "$CAGE" gui
refute "已上锁" test -f "$STATE/mounted"
answers "wrong password" "correct horse" "打开保险箱文件夹"
check  "输错一次再输对" "$CAGE" gui
check  "提示了密码不对" dialog_has "密码不对，请再输一次"
check  "解锁后直接给菜单" left
check  "已打开" test -f "$STATE/mounted"
"$CAGE" close >/dev/null
answers "wrong password" "CANCEL"
"$CAGE" gui
refute "输错后取消，保持上锁" test -f "$STATE/mounted"
answers "CANCEL"
"$CAGE" gui
refute "密码框点取消，保持上锁" test -f "$STATE/mounted"
touch "$STATE/attach-broken"
answers "correct horse" "CANCEL"
"$CAGE" gui
check  "不是密码问题时显示系统的说法" dialog_has "image not recognized"
rm "$STATE/attach-broken"
touch "$STATE/attach-busy"
answers "correct horse" "好"
"$CAGE" gui
check  "系统说映像正忙时，提示已在别处打开" dialog_has "别处打开"
refute "这时不留下没加密的文件夹" test -d "$HOME/Cage"
rm "$STATE/attach-busy"

echo "== 图形界面：占用时上锁 =="
answers "correct horse"; "$CAGE" gui
touch "$STATE/busy"
echo "$HOME/Cage/Applications/Editor.app/Contents/MacOS/Editor" > "$STATE/busy-app"
answers "上锁保险箱" "CANCEL"
"$CAGE" gui
check  "被占用时取消，仍然打开" test -f "$STATE/mounted"
check  "说出是哪个程序在占用" dialog_has "还有程序在用保险箱里的文件：Editor"
rm "$STATE/busy-app"
answers "上锁保险箱" "关掉并上锁" "好"
check  "选择关掉并上锁" "$CAGE" gui
refute "强制后已上锁" test -f "$STATE/mounted"
rm "$STATE/busy"

echo "== 图形界面：拖放 =="
mkdir -p "$HOME/Desktop/项目 A/sub" "$HOME/Desktop/Tool.app/Contents"
echo one > "$HOME/Desktop/项目 A/sub/1.txt"
echo two > "$HOME/Desktop/报告.txt"
echo three > "$HOME/Desktop/keep.txt"
touch "$STATE/attach-elsewhere"
answers "correct horse" "好"
"$CAGE" gui-drop "$HOME/Desktop/keep.txt"
check  "映像在别处打开时不搬" test -f "$HOME/Desktop/keep.txt"
refute "也不往没加密的文件夹里放" test -e "$HOME/Cage/Documents/keep.txt"
check  "说明了原因" dialog_has "别处打开"
rm "$STATE/attach-elsewhere"
answers "correct horse" "搬进去" "好"
check  "锁着时拖放：先问密码再搬" "$CAGE" gui-drop "$HOME/Desktop/项目 A" "$HOME/Desktop/报告.txt" "$HOME/Desktop/Tool.app"
check  "文件夹进了 Documents" test -f "$HOME/Cage/Documents/项目 A/sub/1.txt"
check  "文件进了 Documents" test -f "$HOME/Cage/Documents/报告.txt"
check  "应用进了 Applications" test -d "$HOME/Cage/Applications/Tool.app/Contents"
refute "原处的文件夹已删除" test -e "$HOME/Desktop/项目 A"
refute "原处的文件已删除" test -e "$HOME/Desktop/报告.txt"
check  "提示了 3 个" dialog_has "已放进保险箱：3 个"
check  "确认前列出了要放进去的东西" dialog_has "· 报告.txt"
echo five > "$HOME/Desktop/fail.txt"
touch "$STATE/ditto-fail"
answers "搬进去" "好"
"$CAGE" gui-drop "$HOME/Desktop/fail.txt"
check  "复制失败时原件不动" test -f "$HOME/Desktop/fail.txt"
check  "复制失败时如实报告" dialog_has "已放进保险箱：0 个"
refute "复制失败时不说原处已删除" dialog_has "原处的已删除"
rm "$STATE/ditto-fail"
answers "只复制" "好"
check  "只复制" "$CAGE" gui-drop "$HOME/Desktop/keep.txt"
check  "复制进去了" test -f "$HOME/Cage/Documents/keep.txt"
check  "原件保留" test -f "$HOME/Desktop/keep.txt"
answers "搬进去" "好"
"$CAGE" gui-drop "$HOME/Desktop/keep.txt"
check  "重名时加编号，不覆盖" test -f "$HOME/Cage/Documents/keep 2.txt"
check  "先放进去的那份还在" test -f "$HOME/Cage/Documents/keep.txt"
echo four > "$HOME/Desktop/no.txt"
answers "CANCEL"
"$CAGE" gui-drop "$HOME/Desktop/no.txt"
check  "点取消时原件不动" test -f "$HOME/Desktop/no.txt"
refute "点取消时不放进去" test -e "$HOME/Cage/Documents/no.txt"
answers "搬进去" "好"
"$CAGE" gui-drop "$HOME" "$HOME/Cage/Documents/keep.txt" "$HOME/Cage.sparsebundle" "$HOME/does-not-exist"
check  "拒绝搬整个主目录" test -d "$HOME/Desktop"
check  "保险箱里的文件不会被搬没" test -f "$HOME/Cage/Documents/keep.txt"
check  "拒绝搬保险箱文件本身" test -d "$HOME/Cage.sparsebundle"
check  "如实报告 0 个成功" dialog_has "已放进保险箱：0 个"
check  "列出没处理成功的" dialog_has "没有处理成功"

echo "== 图形界面：设置和体检 =="
answers "设置：自动上锁" "30 分钟" "好"
check  "设置自动上锁 30 分钟" "$CAGE" gui
check  "配置已保存" grep -q "CAGE_IDLE_MIN=30" "$HOME/.config/cage/config"
touch "$STATE/launchctl-fail"
answers "设置：自动上锁" "15 分钟" "好"
"$CAGE" gui
check  "定时任务没启动时如实说明" dialog_has "重新登录一次系统后才会生效"
rm "$STATE/launchctl-fail"
answers "设置：自动上锁" "关闭" "好"
"$CAGE" gui
refute "关闭后定时任务已删除" test -f "$HOME/Library/LaunchAgents/com.cage.autolock.plist"
answers "设置：修改密码" "上锁并继续" "not the password" "brand new pass" "brand new pass" "好"
"$CAGE" gui
check  "旧密码输错时提示没改成" dialog_has "没有改成"
answers "brand new pass" "CANCEL"
"$CAGE" gui
refute "旧密码输错后新密码不生效" test -f "$STATE/mounted"
answers "correct horse" "设置：修改密码" "上锁并继续" "correct horse" "brand new pass" "brand new pass" "好"
"$CAGE" gui
check  "改密码成功" dialog_has "密码已修改"
answers "correct horse" "CANCEL"
"$CAGE" gui
refute "旧密码打不开了" test -f "$STATE/mounted"
answers "brand new pass"
"$CAGE" gui
check  "新密码能打开" test -f "$STATE/mounted"
check  "新旧密码都没出现在命令行参数里" sh -c "! grep -qE 'correct horse|brand new pass' '$STATE/calls'"
answers "给这台电脑体检"
check  "体检能跑完" "$CAGE" gui
check  "体检报告写在保险箱里" grep -q "体检完毕" "$HOME/Cage/Documents/体检结果.txt"
answers "CANCEL"
check  "菜单里点关闭" "$CAGE" gui
check  "之后仍是打开状态" test -f "$STATE/mounted"
"$CAGE" close >/dev/null

echo "== ChatGPT 桌面应用：从保险箱打开 =="
export CAGE_VERIFY_TICKS=4
FAKE="$HOME/Applications/ChatGPT.app"
mkdir -p "$FAKE/Contents/MacOS"
cat > "$FAKE/Contents/MacOS/ChatGPT" <<EOF
#!/bin/bash
echo "chatgpt-launch home=\$CODEX_HOME data=\$CODEX_ELECTRON_USER_DATA_PATH args=\$*" >> "$STATE/calls"
[ -f "$STATE/no-redirect" ] && exit 0
echo token > "\$CODEX_HOME/auth.json"
if [ -f "$STATE/half-redirect" ]; then
  # 只认官方的 CODEX_HOME，网页登录数据仍写在外面的默认位置
  mkdir -p "$HOME/Library/Application Support/Codex"; echo c > "$HOME/Library/Application Support/Codex/Cookies"
  exit 0
fi
[ -f "$STATE/home-only" ] && exit 0
echo x > "\$CODEX_ELECTRON_USER_DATA_PATH/Local State"
EOF
chmod +x "$FAKE/Contents/MacOS/ChatGPT"
CGDIR="$HOME/Cage/Profiles/ChatGPT"

refute "锁着时不能打开 ChatGPT" "$CAGE" chatgpt
"$CAGE" open >/dev/null
check  "打开 ChatGPT" "$CAGE" chatgpt
check  "CODEX_HOME 指向保险箱" grep -qF "chatgpt-launch home=$CGDIR/codex-home " "$STATE/calls"
check  "应用数据目录指向保险箱" grep -qF "data=$CGDIR/app-data args=--user-data-dir=$CGDIR/app-data" "$STATE/calls"
check  "登录文件写在保险箱里" test -f "$CGDIR/codex-home/auth.json"
check  "网页登录数据写在保险箱里" test -f "$CGDIR/app-data/Local State"
refute "主目录里没有生成 .codex" test -e "$HOME/.codex"
"$CAGE" close >/dev/null
refute "上锁后登录文件不可见" test -e "$CGDIR/codex-home/auth.json"
"$CAGE" open >/dev/null
check  "再打开后登录文件还在" test -f "$CGDIR/codex-home/auth.json"

touch "$STATE/no-redirect"
out=$("$CAGE" chatgpt 2>&1)
check  "数据没写进保险箱时报警" out_has "$out" "没有检测到它把数据写进保险箱"
rm "$STATE/no-redirect"
touch "$STATE/home-only"
refute "只写了 CODEX_HOME、没写网页数据目录时不算成功" "$CAGE" chatgpt
rm "$STATE/home-only"
touch "$STATE/half-redirect"
out=$("$CAGE" chatgpt 2>&1); rc=$?
check  "网页登录数据仍写在外面时报失败" test "$rc" -ne 0
check  "并列出它写到了哪" out_has "$out" "它写到了：$HOME/Library/Application Support/Codex"
rm "$STATE/half-redirect"
rm -rf "$HOME/Library/Application Support/Codex"
touch "$STATE/chatgpt-running"
: > "$STATE/calls"
out=$("$CAGE" chatgpt 2>&1)
check  "普通 ChatGPT 开着时要求先退出" out_has "$out" "还开着"
refute "这时没有启动应用" grep -q chatgpt-launch "$STATE/calls"
rm "$STATE/chatgpt-running"

echo com.openai.chat > "$STATE/bundle-id"
out=$("$CAGE" chatgpt 2>&1)
check  "旧版 Classic 被拒绝" out_has "$out" "Classic"
echo com.example.other > "$STATE/bundle-id"
: > "$STATE/calls"
refute "不认识的版本被拒绝" "$CAGE" chatgpt
refute "被拒绝时没有启动应用" grep -q chatgpt-launch "$STATE/calls"
rm "$STATE/bundle-id"
mv "$FAKE" "$FAKE.away"
refute "没装 ChatGPT 时报错" "$CAGE" chatgpt
mv "$FAKE.away" "$FAKE"

echo "== ChatGPT 桌面应用：封存外面的旧数据 =="
make_outside() {
  mkdir -p "$HOME/.codex/sessions" "$HOME/.codex/packages" "$HOME/Library/Application Support/Codex/Default"
  echo token > "$HOME/.codex/auth.json"
  echo chat > "$HOME/.codex/sessions/a.jsonl"
  echo db > "$HOME/.codex/state_5.sqlite"
  echo bin > "$HOME/.codex/packages/keep"
  echo cookie > "$HOME/Library/Application Support/Codex/Default/Cookies"
}
sealed() { ls -d "$HOME/Cage/Documents/封存的旧 ChatGPT 数据 "* 2>/dev/null | tail -n 1; }
check  "外面没有东西时 seal 不报错" "$CAGE" chatgpt-seal
make_outside
out=$("$CAGE" chatgpt 2>&1)
check  "打开时提醒外面有残留" out_has "$out" "chatgpt-seal"
out=$("$CAGE" audit 2>&1)
check  "体检列出外面的登录文件" out_has "$out" ".codex/auth.json"
touch "$STATE/chatgpt-running"
refute "ChatGPT 开着时不封存" "$CAGE" chatgpt-seal
check  "开着时原件不动" test -f "$HOME/.codex/auth.json"
rm "$STATE/chatgpt-running"
check  "封存成功" "$CAGE" chatgpt-seal
S=$(sealed)
check  "登录文件进了保险箱" test -f "$S/.codex/auth.json"
check  "会话记录进了保险箱" test -f "$S/.codex/sessions/a.jsonl"
check  "数据库进了保险箱" test -f "$S/.codex/state_5.sqlite"
check  "Cookie 进了保险箱" test -f "$S/Library/Application Support/Codex/Default/Cookies"
refute "外面的登录文件已删除" test -e "$HOME/.codex/auth.json"
refute "外面的会话记录已删除" test -e "$HOME/.codex/sessions"
refute "外面的 Cookie 已删除" test -e "$HOME/Library/Application Support/Codex"
check  "程序自己的组件没被动" test -f "$HOME/.codex/packages/keep"
out=$("$CAGE" audit 2>&1)
check  "封存后体检不再报" out_has "$out" "没有发现 ChatGPT / Codex 的登录信息"

echo "== ChatGPT 桌面应用：图形界面 =="
MENU="打开 ChatGPT（含 Codex）"
make_outside
answers "$MENU" "不封存，直接打开"
check  "选不封存也能打开" "$CAGE" gui
check  "不封存时外面的原件保留" test -f "$HOME/.codex/auth.json"
check  "提示了残留的风险" dialog_has "机主能看到"
check  "对话框的回答都用完了" left
touch "$STATE/chatgpt-running"
: > "$STATE/calls"
answers "$MENU" "好"
"$CAGE" gui
check  "普通 ChatGPT 开着时要求先退出" dialog_has "还开着"
check  "开着时原件不动" test -f "$HOME/.codex/auth.json"
refute "开着时没有启动应用" grep -q chatgpt-launch "$STATE/calls"
rm "$STATE/chatgpt-running"
answers "$MENU" "CANCEL"
"$CAGE" gui
refute "封存对话框点取消时不启动" grep -q chatgpt-launch "$STATE/calls"
answers "$MENU" "封存后打开" "好"
check  "界面里封存并打开" "$CAGE" gui
refute "外面的登录文件已删除" test -e "$HOME/.codex/auth.json"
check  "封存后启动了应用" grep -q chatgpt-launch "$STATE/calls"
check  "成功后发了通知" dialog_has "ChatGPT 已打开，数据存在保险箱里"
check  "对话框的回答都用完了" left
rm -f "$CGDIR/codex-home/auth.json"
: > "$STATE/calls"
answers "$MENU" "CANCEL"
"$CAGE" gui
check  "第一次打开前先说明" dialog_has "第一次要重新登录"
check  "说明了聊天记录在服务器上" dialog_has "OpenAI 的服务器"
refute "说明页点取消就不启动" grep -q chatgpt-launch "$STATE/calls"
answers "$MENU" "打开"
"$CAGE" gui
check  "说明页点打开后启动" grep -q chatgpt-launch "$STATE/calls"
answers "$MENU"
"$CAGE" gui
refute "已登录后不再重复说明" dialog_has "第一次要重新登录"
touch "$STATE/no-redirect"
answers "$MENU" "好"
"$CAGE" gui
check  "界面里数据没写进保险箱时报警" dialog_has "请先不要登录"
rm "$STATE/no-redirect"

echo "== 拖应用进来时的提醒 =="
mkdir -p "$HOME/Desktop/Other.app/Contents"
echo f > "$HOME/Desktop/plain.txt"
answers "只复制" "好"
"$CAGE" gui-drop "$HOME/Desktop/Other.app"
check  "拖应用时提醒数据不跟着走" dialog_has "搬进来的只是应用本身"
answers "只复制" "好"
"$CAGE" gui-drop "$HOME/Desktop/plain.txt"
refute "只拖文件时不提醒" dialog_has "搬进来的只是应用本身"

echo "== Codex 命令行 =="
mkdir -p "$TMP/cli"
cat > "$TMP/cli/codex" <<EOF
#!/bin/bash
echo "codex-cli home=\$CODEX_HOME args=\$*" >> "$STATE/calls"
EOF
chmod +x "$TMP/cli/codex"
check  "cage codex 能运行" env PATH="$TMP/cli:$PATH" "$CAGE" codex exec hello
check  "Codex 的数据目录在保险箱里" grep -qF "codex-cli home=$CGDIR/codex-home args=exec hello" "$STATE/calls"
refute "没装 codex 时报错" "$CAGE" codex
"$CAGE" close >/dev/null
refute "锁着时 cage codex 拒绝" env PATH="$TMP/cli:$PATH" "$CAGE" codex

echo "== 从保险箱打开其他应用 =="
"$CAGE" open >/dev/null
APPS="$HOME/Cage/Applications"
make_app() {
  # $1 名字  $2 标识  之后从标准输入读可执行文件的内容
  mkdir -p "$APPS/$1.app/Contents/MacOS"
  echo "$2" > "$APPS/$1.app/Contents/id"
  echo run > "$APPS/$1.app/Contents/exe"
  cat > "$APPS/$1.app/Contents/MacOS/run"
  chmod +x "$APPS/$1.app/Contents/MacOS/run"
}
# 听话的应用：把数据写进 --user-data-dir，另外写一点缓存
make_app Good com.test.good <<EOF
#!/bin/bash
dir="\${1#--user-data-dir=}"
echo x > "\$dir/Cookies"
mkdir -p "$HOME/Library/Caches/com.test.good"; echo c > "$HOME/Library/Caches/com.test.good/c"
EOF
# 不听话的应用：无视参数，写在外面
make_app Bad com.test.bad <<EOF
#!/bin/bash
mkdir -p "$HOME/Library/Application Support/com.test.bad"; echo x > "$HOME/Library/Application Support/com.test.bad/Cookies"
EOF
# 两头都写的应用
make_app Both com.test.both <<EOF
#!/bin/bash
dir="\${1#--user-data-dir=}"
echo x > "\$dir/Cookies"
mkdir -p "$HOME/Library/Application Support/Both"; echo x > "$HOME/Library/Application Support/Both/db"
EOF
# 什么都不写的应用
make_app Quiet com.test.quiet <<EOF
#!/bin/bash
exit 0
EOF
make_app Boxed com.test.boxed <<EOF
#!/bin/bash
echo launched > "$STATE/boxed-launched"
EOF
make_app Busy com.test.busy <<EOF
#!/bin/bash
echo launched > "$STATE/busy-launched"
EOF

out=$("$CAGE" run Good 2>&1); rc=$?
check  "听话的应用：返回成功" test "$rc" -eq 0
check  "听话的应用：报告数据进了保险箱" out_has "$out" "它把数据存进了保险箱"
check  "听话的应用：数据确实在保险箱里" test -f "$HOME/Cage/Profiles/Apps/com.test.good/Cookies"
check  "听话的应用：如实列出外面的缓存" out_has "$out" "Library/Caches/com.test.good"
out=$("$CAGE" run Bad 2>&1); rc=$?
check  "不听话的应用：返回失败" test "$rc" -ne 0
check  "不听话的应用：报告仍写在外面" out_has "$out" "仍然把数据写在保险箱外面"
check  "不听话的应用：列出写到了哪" out_has "$out" "Library/Application Support/com.test.bad"
out=$("$CAGE" run Both 2>&1); rc=$?
check  "两头都写的应用：算作没保护" test "$rc" -ne 0
check  "两头都写的应用：按应用名也能发现" out_has "$out" "Library/Application Support/Both"
out=$("$CAGE" run Quiet 2>&1); rc=$?
check  "什么都不写的应用：不算成功" test "$rc" -ne 0
check  "什么都不写的应用：报告没法确认" out_has "$out" "没法确认"
out=$("$CAGE" run Boxed 2>&1)
check  "沙盒应用：说明保护不了" out_has "$out" "沙盒应用"
refute "沙盒应用：没有启动" test -e "$STATE/boxed-launched"
echo "$APPS/Busy.app/Contents/MacOS/run" > "$STATE/busy-app"
out=$("$CAGE" run Busy 2>&1)
check  "已在运行的应用：要求先退出" out_has "$out" "已经在运行"
refute "已在运行的应用：没有再启动" test -e "$STATE/busy-launched"
rm "$STATE/busy-app"
mkdir -p "$APPS/Odd (Beta).app/Contents/MacOS"
echo com.test.odd > "$APPS/Odd (Beta).app/Contents/id"; echo run > "$APPS/Odd (Beta).app/Contents/exe"
printf '#!/bin/bash\necho launched > "%s/odd-launched"\n' "$STATE" > "$APPS/Odd (Beta).app/Contents/MacOS/run"
chmod +x "$APPS/Odd (Beta).app/Contents/MacOS/run"
echo "$APPS/Odd (Beta).app/Contents/MacOS/run" > "$STATE/busy-app"
out=$("$CAGE" run "Odd (Beta)" 2>&1)
check  "名字里有括号的应用也能认出已在运行" out_has "$out" "已经在运行"
rm "$STATE/busy-app"
rm -r "$APPS/Odd (Beta).app"
refute "找不到的应用报错" "$CAGE" run Nope
check  "可以用完整路径指定" "$CAGE" run "$APPS/Good.app"
: > "$STATE/calls"
"$CAGE" run "$FAKE" >/dev/null 2>&1
check  "ChatGPT 自动走专门的流程" grep -q "chatgpt-launch home=$CGDIR/codex-home" "$STATE/calls"

OTHER="打开其他应用…"
answers "$OTHER" "Good" "好"
check  "界面：打开听话的应用" "$CAGE" gui
check  "界面：报告成功" dialog_has "它把数据存进了保险箱"
check  "界面：列表里有搬进来的应用" dialog_has "Bad|Both"
answers "$OTHER" "Bad" "好"
"$CAGE" gui
check  "界面：报告不听话的应用" dialog_has "建议现在就退出它"
answers "$OTHER" "CANCEL"
check  "界面：列表里点取消" "$CAGE" gui
mv "$HOME/Cage/Applications" "$HOME/Cage/Applications.away"
mkdir "$HOME/Cage/Applications"
answers "$OTHER" "好"
"$CAGE" gui
check  "界面：保险箱里没有应用时给出指引" dialog_has "保险箱里还没有应用"
"$CAGE" close >/dev/null
refute "锁着时 cage run 拒绝" "$CAGE" run Good

echo "== Claude 桌面应用 =="
CL="$HOME/Applications/Claude.app"
mkdir -p "$CL/Contents/MacOS"
echo com.anthropic.claudefordesktop > "$CL/Contents/id"
echo Claude > "$CL/Contents/exe"
cat > "$CL/Contents/MacOS/Claude" <<EOF
#!/bin/bash
echo "claude-launch config=\$CLAUDE_CONFIG_DIR tmp=\$CLAUDE_CODE_TMPDIR udd=\${CLAUDE_USER_DATA_DIR:-unset} n=\$# args=\$*" >> "$STATE/calls"
if [ -f "$STATE/no-redirect" ]; then
  mkdir -p "$HOME/Library/Application Support/Claude"; echo x > "$HOME/Library/Application Support/Claude/Cookies"
  exit 0
fi
[ -f "$STATE/silent" ] && exit 0
dir="\${1#--user-data-dir=}"
echo x > "\$dir/Cookies"
EOF
chmod +x "$CL/Contents/MacOS/Claude"
CLDIR="$HOME/Cage/Profiles/Claude"

refute "锁着时不能打开 Claude" "$CAGE" claude-app
"$CAGE" open >/dev/null
: > "$STATE/calls"
check  "打开 Claude" env CLAUDE_USER_DATA_DIR=/somewhere "$CAGE" claude-app
check  "数据目录用启动参数指向保险箱" grep -qF "n=1 args=--user-data-dir=$CLDIR/app-data" "$STATE/calls"
check  "Claude Code 目录指向保险箱" grep -qF "claude-launch config=$CLDIR/claude-config tmp=$CLDIR/tmp " "$STATE/calls"
check  "不把会被忽略的环境变量传进去" grep -qF "udd=unset" "$STATE/calls"
check  "登录数据写在保险箱里" test -f "$CLDIR/app-data/Cookies"
refute "外面没有生成 Claude 数据目录" test -e "$HOME/Library/Application Support/Claude"
"$CAGE" close >/dev/null
refute "上锁后登录数据不可见" test -e "$CLDIR/app-data/Cookies"
"$CAGE" open >/dev/null

touch "$STATE/silent"
out=$("$CAGE" claude-app 2>&1); rc=$?
check  "什么都没写进保险箱时报警" out_has "$out" "没有把数据写进保险箱"
check  "报警时返回失败" test "$rc" -ne 0
rm "$STATE/silent"
touch "$STATE/no-redirect"
out=$("$CAGE" claude-app 2>&1)
check  "仍写在外面时报警并列出位置" out_has "$out" "它写到了：$HOME/Library/Application Support/Claude"
rm "$STATE/no-redirect"
touch "$STATE/claude-running"
: > "$STATE/calls"
out=$("$CAGE" claude-app 2>&1)
check  "普通 Claude 开着时要求先退出" out_has "$out" "还开着"
refute "这时没有启动应用" grep -q claude-launch "$STATE/calls"
rm "$STATE/claude-running"
out=$("$CAGE" claude-app 2>&1)
check  "外面有残留时提醒封存" out_has "$out" "claude-seal"

echo other.id > "$CL/Contents/id"
refute "不认识的 Claude 版本被拒绝" "$CAGE" claude-app
echo com.anthropic.claudefordesktop > "$CL/Contents/id"

echo "== Claude：封存外面的旧数据 =="
make_claude_outside() {
  mkdir -p "$HOME/Library/Application Support/Claude" "$HOME/.claude/projects/p" "$HOME/.claude/skills" "$HOME/Claude"
  echo cookie > "$HOME/Library/Application Support/Claude/Cookies"
  echo chat > "$HOME/.claude/projects/p/s.jsonl"
  echo hist > "$HOME/.claude/history.jsonl"
  echo acct > "$HOME/.claude.json"
  echo set > "$HOME/.claude/settings.json"
  echo skill > "$HOME/.claude/skills/a"
  echo art > "$HOME/Claude/out.txt"
}
csealed() { ls -d "$HOME/Cage/Documents/封存的旧 Claude 数据 "* 2>/dev/null | tail -n 1; }
make_claude_outside
out=$("$CAGE" audit 2>&1)
check  "体检列出外面的 Claude 记录" out_has "$out" ".claude/projects"
touch "$STATE/claude-running"
refute "Claude 开着时不封存" "$CAGE" claude-seal
check  "开着时原件不动" test -f "$HOME/.claude/history.jsonl"
rm "$STATE/claude-running"
touch "$STATE/claude-cli-running"
refute "Claude Code 在运行时不封存" "$CAGE" claude-seal
check  "这时原件不动" test -f "$HOME/.claude/history.jsonl"
rm "$STATE/claude-cli-running"
out=$("$CAGE" claude-seal 2>&1); rc=$?
check  "封存成功" test "$rc" -eq 0
check  "如实说明一起搬走了什么" out_has "$out" "一起搬走的还有"
check  "提醒钥匙串里的令牌要另外退出登录" out_has "$out" "claude /logout"
S=$(csealed)
check  "会话记录进了保险箱" test -f "$S/.claude/projects/p/s.jsonl"
check  "应用数据进了保险箱" test -f "$S/Library/Application Support/Claude/Cookies"
check  "账号信息进了保险箱" test -f "$S/.claude.json"
check  "生成的文件进了保险箱" test -f "$S/Claude/out.txt"
refute "外面的会话记录已删除" test -e "$HOME/.claude/projects"
refute "外面的应用数据已删除" test -e "$HOME/Library/Application Support/Claude"
refute "外面的输入历史已删除" test -e "$HOME/.claude/history.jsonl"
check  "设置没被动" test -f "$HOME/.claude/settings.json"
check  "技能没被动" test -f "$HOME/.claude/skills/a"
check  "保险箱本身没被当成 Claude 文件夹" test -d "$HOME/Cage/Documents"
out=$("$CAGE" audit 2>&1)
check  "封存后体检不再报" out_has "$out" "没有发现 Claude 的登录信息"

echo "== Claude：图形界面 =="
CMENU="打开 Claude"
make_claude_outside
touch "$STATE/claude-cli-running"
: > "$STATE/calls"
answers "$CMENU" "封存后打开" "好"
"$CAGE" gui
check  "Claude Code 在运行时不封存" dialog_has "Claude Code 还在终端里运行"
check  "这时原件不动" test -f "$HOME/.claude/history.jsonl"
refute "这时也不启动" grep -q claude-launch "$STATE/calls"
rm "$STATE/claude-cli-running"
answers "$CMENU" "封存后打开" "好"
check  "界面里封存并打开" "$CAGE" gui
check  "封存前如实说明会搬走什么" dialog_has "会一起搬走的还有"
refute "外面的会话记录已删除" test -e "$HOME/.claude/projects"
check  "封存后启动了 Claude" grep -q claude-launch "$STATE/calls"
check  "成功后发了通知" dialog_has "Claude 已打开，数据存在保险箱里"
check  "对话框的回答都用完了" left
make_claude_outside
answers "$CMENU" "不封存，直接打开"
"$CAGE" gui
check  "不封存时外面的原件保留" test -f "$HOME/.claude/history.jsonl"
"$CAGE" claude-seal >/dev/null 2>&1
touch "$STATE/claude-running"
: > "$STATE/calls"
answers "$CMENU" "好"
"$CAGE" gui
check  "普通 Claude 开着时要求先退出" dialog_has "还开着"
refute "这时没有启动" grep -q claude-launch "$STATE/calls"
rm "$STATE/claude-running"
mv "$CLDIR/app-data" "$CLDIR/app-data.old"
answers "$CMENU" "CANCEL"
"$CAGE" gui
check  "第一次打开前先说明" dialog_has "第一次要重新登录"
check  "说明了聊天记录在服务器上" dialog_has "Anthropic 的服务器"
refute "说明页点取消就不启动" grep -q claude-launch "$STATE/calls"
answers "$CMENU" "打开"
"$CAGE" gui
check  "说明页点打开后启动" grep -q claude-launch "$STATE/calls"
answers "$CMENU"
"$CAGE" gui
refute "之后不再重复说明" dialog_has "第一次要重新登录"
touch "$STATE/no-redirect"
answers "$CMENU" "好"
"$CAGE" gui
check  "界面里仍写在外面时报警" dialog_has "请先不要登录"
rm "$STATE/no-redirect"
"$CAGE" claude-seal >/dev/null 2>&1
: > "$STATE/calls"
"$CAGE" run "$CL" >/dev/null 2>&1
check  "通用入口遇到 Claude 自动走专门流程" grep -qF "claude-launch config=$CLDIR/claude-config" "$STATE/calls"

echo "== Claude Code 命令行 =="
cat > "$TMP/cli/claude" <<EOF
#!/bin/bash
echo "claude-cli config=\$CLAUDE_CONFIG_DIR tmp=\$CLAUDE_CODE_TMPDIR token=\${CLAUDE_CODE_OAUTH_TOKEN:-none} args=\$*" >> "$STATE/calls"
EOF
chmod +x "$TMP/cli/claude"
check  "cage claude 能运行" env PATH="$TMP/cli:$PATH" "$CAGE" claude -p hi
check  "Claude Code 的目录和临时文件在保险箱里" grep -qF "claude-cli config=$CLDIR/claude-config tmp=$CLDIR/tmp token=none args=-p hi" "$STATE/calls"
refute "没输入令牌时不保存" sh -c "echo | '$CAGE' claude-token"
refute "没输入时不留令牌文件" test -e "$CLDIR/oauth-token"
check  "保存令牌" sh -c "echo sk-test-token | '$CAGE' claude-token"
check  "令牌存在保险箱里" grep -qx "sk-test-token" "$CLDIR/oauth-token"
env PATH="$TMP/cli:$PATH" "$CAGE" claude >/dev/null
check  "有令牌时用保险箱里的令牌" grep -qF "token=sk-test-token" "$STATE/calls"
check  "令牌没有出现在命令行参数里" sh -c "! grep -E '^(hdiutil|open|launchctl) ' '$STATE/calls' | grep -q sk-test-token"
check  "删除令牌" "$CAGE" claude-token --remove
refute "令牌文件已删除" test -e "$CLDIR/oauth-token"
refute "没装 claude 时报错" "$CAGE" claude
"$CAGE" close >/dev/null
refute "锁着时 cage claude 拒绝" env PATH="$TMP/cli:$PATH" "$CAGE" claude

echo "== 写法检查 =="
# macOS 自带的 bash 3.2 会把紧跟在变量名后面的中文字节也当成变量名，报 unbound variable 并中断。
# 所以脚本里不允许出现 "$名字" 后面直接跟中文的写法，必须写成 "${名字}"。
refute "变量名后面没有直接跟中文" env LC_ALL=C grep -nE '\$([A-Za-z_][A-Za-z0-9_]*|[0-9#?*@])[^[:print:][:space:]]' "$ROOT/cage" "$ROOT/install.sh" "$ROOT/tests/mac-smoke.sh"

echo "== 测试和界面对得上 =="
refute "所有回答都是对话框里真有的按钮或选项" test -s "$STATE/stub-errors"
[ -s "$STATE/stub-errors" ] && sed 's/^/    /' "$STATE/stub-errors"

echo
echo "通过 $PASS 项，失败 $FAIL 项"
[ "$FAIL" -eq 0 ]
