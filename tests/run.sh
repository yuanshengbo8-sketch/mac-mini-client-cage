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
case "\$1" in
  create)
    for last; do :; done
    mkdir -p "\$last"
    ;;
  attach)
    [ -f "\$STATE/wrong-password" ] && exit 1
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
  chpass) ;;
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

stub ditto <<'EOF'
#!/bin/bash
mkdir -p "$2" && cp -R "$1/." "$2/"
EOF

for name in open osascript launchctl; do
  stub "$name" <<EOF
#!/bin/bash
echo "$name \$*" >> "$STATE/calls"
exit 0
EOF
done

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
rm "$STATE/busy"

echo "== 挂载点被占用 =="
mkdir -p "$HOME/Cage"; echo x > "$HOME/Cage/stray"
refute "挂载点非空时 open 拒绝" "$CAGE" open
rm -rf "$HOME/Cage"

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

echo
echo "通过 $PASS 项，失败 $FAIL 项"
[ "$FAIL" -eq 0 ]
