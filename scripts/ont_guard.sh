#!/bin/sh
# ont_guard.sh - 在常开主路由（OpenWrt / ImmortalWrt）上运行
# 作用：光猫重启后，自动通过 Telnet 登录，冻结原厂固件里的运营商监控/代理进程
#
# 前置条件：
#   1. 已按 docs/stock-debloat.md 在光猫上开启 LAN 侧 Telnet、关闭/禁用插件；
#   2. 主路由可以访问光猫管理地址（默认 192.168.10.10）；
#   3. 主路由装有 nc（OpenWrt 默认 busybox nc 即可）、crond 正在运行；
#   4. crontab 中添加：* * * * * /root/ont_guard.sh >/dev/null 2>&1
#
# 原理：
#   光猫 rootfs 是 initramfs，重启后 starnet / ctsgw_proxyd / osgid / java / cpulimit
#   会被光猫 pc 进程管理器重新拉起，而光猫没有持久化开机自启位置。
#   本脚本利用光猫 /etc/passwd 对 csp 可写（666）的特性，临时追加空密码 root 账户
#   sgr1，su 到 root 后对目标进程执行 kill -STOP（不会触发 pc 重启），随即删除 sgr1。
#   成功后记录时间戳，30 分钟内不重复登录；ping 不通（光猫重启）则清除状态立刻重做。

ONT="${ONT:-192.168.10.10}"
TELNET_USER="${TELNET_USER:-admin}"
TELNET_PASS="${TELNET_PASS:-CHANGE_ME}"     # 改成你光猫的 Telnet 密码
TARGETS="starnet ctsgw_proxyd osgid java cpulimit"

STATE=/tmp/ont_guard.state
LOG=/tmp/ont_guard.log

ping -c1 -W1 "$ONT" >/dev/null 2>&1 || { rm -f "$STATE"; exit 0; }

now=$(date +%s)
last=$(cat "$STATE" 2>/dev/null || echo 0)
[ $((now - last)) -lt 1800 ] 2>/dev/null && exit 0

KILL_CMD="kill -STOP"
for t in $TARGETS; do KILL_CMD="$KILL_CMD \$(pidof $t)"; done

out=$({
  sleep 1; printf '%s\r\n' "$TELNET_USER"; sleep 1;
  printf '%s\r\n' "$TELNET_PASS"; sleep 1;
  printf 'grep -q "^sgr1:" /etc/passwd || echo "sgr1::0:0:root:/:/bin/sh" >> /etc/passwd\r\n'; sleep 1;
  printf 'su sgr1\r\n'; sleep 1;
  printf '%s 2>/dev/null\r\n' "$KILL_CMD"; sleep 1;
  printf 'grep -v "^sgr1:" /etc/passwd > /tmp/pw.tmp; cat /tmp/pw.tmp > /etc/passwd; rm -f /tmp/pw.tmp\r\n'; sleep 1;
  printf 'echo GUARD_DONE\r\n'; sleep 1;
  printf 'exit\r\nexit\r\n';
} | nc "$ONT" 23 2>/dev/null)

if echo "$out" | grep -q GUARD_DONE; then
  echo "$now" > "$STATE"
  echo "$(date '+%F %T') freeze ok" >> "$LOG"
else
  echo "$(date '+%F %T') freeze FAIL" >> "$LOG"
fi
