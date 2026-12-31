# 原厂固件屏蔽运营商监控组件：原理与步骤

适用设备：ZTE SG350H（ZX279133），中国移动定制原厂固件（Linux 4.19.136，web 后台 ZTE 风格 `.gch` 页面）。

## 0. 先了解文件系统布局

光猫上实际可持久化的分区（`/proc/mtd` + `mount`）：

| 分区 | 挂载点 | 文件系统 | 用途 |
|---|---|---|---|
| mtd2 | `/tagparam` | jffs2 | 设备参数标签（PON 信息等） |
| mtd5 | `/userconfig` | jffs2 | 用户配置（`/userconfig/cfg/db_user_cfg.xml`） |
| mtd8 | `/wlan` | jffs2 | WiFi 配置 |
| mtd9 | `/usr/local/upgrade_module` | jffs2 | 升级模块（含 `phoneapp`） |
| mtd10 | `/usr/local/osgi` | jffs2 | **OSGi 插件目录（持久）** |
| mtd11 | `/usr/data` | jffs2 | 插件数据、日志（持久） |
| mtd14 | `/bob_datas` | jffs2 | 杂项数据 |
| - | `/` | rootfs（initramfs） | **每次重启从内存镜像重建** |

关键结论：

- `/etc`、`/bin`、`/sbin` 都在 rootfs 内存镜像里，重启即恢复。
- `/etc/init.d/rcS` 只加载 `/etc/default/*` 与 `/etc/rcS.d/*`，没有任何一个持久分区里的脚本会在开机时执行。
- 光猫自带 `/usr/sbin/crond`、`/usr/bin/crontab`，但默认**没有运行**，`/var/spool/cron/crontabs` 目录也不存在。
- 因此「经久有效」的改动只能放在 JFFS2 分区（插件 jar、felix 缓存、`/userconfig` 配置、`/usr/data` 里的备份/脚本），无法在光猫上做持久的开机自启动。

## 1. Telnet 登录与临时 root 提权

先决条件：已通过 Web 后台（`安全 -> Telnet` 页面）开启 LAN 侧 Telnet。原厂 `tele_sec_tserver_t.gch` 里有两个开关，`TS_Enable=1` 但 `Lan_Enable=0` 时本机仍然连不上，必须把 LAN 侧也打开。

Telnet 登录后得到的是 `csp` 用户（`uid=108`），没有 root 权限。提权方式：

- `telnetd` 以 `csp` 身份运行，`/etc/passwd` 是 **`666` 权限（`cspd` 会执行 chmod）**，可以直接改写。
- 追加一个空密码的 uid=0 账户，再用 busybox 的 `su` 切过去：

```sh
cp /etc/passwd /var/tmp/passwd.bak
echo 'sgr1::0:0:root:/:/bin/sh' >> /etc/passwd
su sgr1
id      # uid=0(root)
```

- 操作完成后立刻恢复：

```sh
grep -v '^sgr1:' /etc/passwd > /var/tmp/pw.tmp
cat /var/tmp/pw.tmp > /etc/passwd
rm -f /var/tmp/pw.tmp /var/tmp/passwd.bak
```

> 注意：`su` 在 `csp` 下直接执行会要求密码，空密码账户的 `su sgr1` 可以直接进入；部分固件里 `busybox` 带特殊权限位，不影响本方法。

## 2. 禁用 Java OSGi 运营商插件（持久）

目标插件（位于 `/usr/local/osgi/local/osgi/felix/bundle/`）：

- `plugin-area/*.jar` 中的 `andlink`、`appcore`、`cmccdpi`、`wuyougateway`、`speedtest` 等（共 10 个）
- `plugin-area/*/plugin.cfg`（预装清单，规定每个地区预装哪些插件）
- `/usr/data/o_ins/felix-cache`（Felix bundle 缓存）

root 下执行：

```sh
# ① 备份（1.7MB 左右，持久分区）
tar czf /usr/data/osgi_plugin_backup.tgz -C /usr/local/osgi/local osgi

# ② 预装清单清零
B=/usr/local/osgi/local/osgi/felix/bundle
for f in $(find $B/plugin-area -name '*.cfg'); do echo 'PreInstallNum:0' > $f; done

# ③ 插件 jar 改名
cd $B/plugin-area
for f in *.jar; do
  case "$f" in
    *andlink*|*cmccdpi*|*appcore*|*wuyou*|*speedtest*) mv "$f" "$f.disabled" ;;
  esac
done

# ④ 移走旧 felix 缓存（里面是已解压/已激活的插件 bundle）
mv /usr/data/o_ins/felix-cache /usr/data/o_ins/felix-cache.disabled
```

完成后再冻结/重启 OSGi：`osgid`、`java`、`cpulimit` 停止后 `pc` 会重新拉起它们，但新缓存里只会生成基础 bundle（约 9 个），不再出现 `andlink` / `cmccdpi`，`5080`、`8080` 监听端口也消失。

## 3. 关闭 TR-069 远程管理（持久）

Web 后台路径：`管理 -> TR-069`（页面 `net_tr069_basic_t.gch`，JS 逻辑在 `net_tr069_basic_js.gch`，保存到 `manage_tr069_gch.gch`）。

- 默认 ACS 地址：`http://RMS.<省>.chinamobile.com:5481`，周期上报 43200 秒。
- 直接把 `Frm_URL` 改成本机不可达地址 `http://127.0.0.1:1`，并把周期上报开关取消，提交。
- 验证：重新打开该页，URL 与「周期上报」开关保持修改后的值；连接请求端口 `58000` 不再监听。

> 后台很多配置页直接 POST `IF_ACTION=apply` 会 400，需要用真实浏览器在首页 `mainFrame` 里提交（无头 Edge / CDP 脚本即可）；直接改数据库需另算。

## 4. 冻结原生运营商守护进程（易失，需要重启兜底）

root 下确认目标进程：

```sh
ps w | grep -E 'starnet|ctsgw_proxyd|osgid|java|cpulimit' | grep -v grep
```

- `starnet`：审计/管理进程（含 l7-audit、wifidog 逻辑）
- `ctsgw_proxyd`：远程 WIFI/配置代理
- `osgid` / `java` / `cpulimit`：OSGi 框架运行时

不要用 `kill -9`：它们由 `pc`（由 `cspd_misc` 拉起）监管，杀掉会自动重启。
用 `SIGSTOP` 冻结成 `T` 状态，`pc` 不会重建：

```sh
kill -STOP $(pidof starnet) $(pidof ctsgw_proxyd) $(pidof osgid) $(pidof java) $(pidof cpulimit)
# 确认状态都是 T
for p in $(pidof starnet ctsgw_proxyd osgid java cpulimit); do
  echo -n "$p "; cut -d' ' -f3 /proc/$p/stat
done
```

**注意**：这几个二进制在 rootfs 内存镜像里，光猫重启后会重新运行，需要重新冻结（见第 5 节）。

## 5. 重启后的自动兜底：主路由定时脚本

由于光猫自身无处挂开机自启，把兜底放在一台常开的主路由（OpenWrt / ImmortalWrt）上：

- 把本仓库的 `scripts/ont_guard.sh` 放到主路由 `/root/ont_guard.sh`，修改顶部光猫地址、Telnet 账号密码与 `nc` 路径；
- 在主路由 `/etc/crontabs/root` 追加：

```sh
* * * * * /root/ont_guard.sh >/dev/null 2>&1
```

- 脚本每分钟运行：`ping` 光猫，不通则清除状态；光猫恢复后自动 Telnet 登录 → 临时追加 `sgr1` → `su sgr1` → `kill -STOP` → 立即删除 `sgr1` → 记录成功时间，30 分钟内不重复登录。
- 状态文件 `/tmp/ont_guard.state`，日志 `/tmp/ont_guard.log`。

已经在 ImmortalWrt 主路由上验证：手动执行与 cron 自动触发均返回 `GUARD_DONE`，目标进程状态全部为 `T`，`/etc/passwd` 恢复原样（无 `sgr1` 残留）。

## 6. 保留项（不要动）

`cspd`、`httpd`、`telnetd`、`dhcps`、`gpon_omci`、`phoneapp`、`raserver`、`nethack` 等是基础服务与 Web 后端的运行依赖，停止或删除会导致后台/管理面异常。

## 7. 验证清单

```sh
# 1) 插件路径：jar 已改名，预装清单为 0
ls /usr/local/osgi/local/osgi/felix/bundle/plugin-area/*.jar.disabled | wc -l
grep -l PreInstall_ /usr/local/osgi/local/osgi/felix/bundle/plugin-area/*/*.cfg

# 2) 新缓存里不再出现运营商插件
grep -a -o -h -E 'com\.[A-Za-z0-9_.-]+' /usr/data/o_ins/felix-cache/bundle*/bundle.info | sort -u

# 3) 进程状态都是 T
for p in $(pidof starnet ctsgw_proxyd osgid java cpulimit); do echo -n "$p "; cut -d' ' -f3 /proc/$p/stat; done

# 4) 监听端口：没有 5080 / 8080 / 58000
netstat -lnt | grep -E ':(5080|8080|58000) '
```

以及：

- Web 后台/ Telnet 正常；
- 主路由 PPPoE 拨号、上网正常；
- TR-069 页面 URL 与周期上报开关已修改；
- 重启光猫后等待约 1 分钟，第 3、4 步重新成立，`/etc/passwd` 无 `sgr1` 残留。

## 8. 边界与回滚

**何时会失效/回滚：**

| 操作 | 影响 |
|---|---|
| 光猫恢复出厂 / 重新切地区 | `/userconfig` 重置：TR-069、Telnet 配置、WAN 桥接都会回滚，需要重做并重跑守护；插件禁用与 felix 缓存位于独立 JFFS2 分区，一般还在 |
| 重刷原厂固件 / 运营商远程固件升级 | 全部失效，需重新配置 |
| 主路由被恢复出厂 / 长期关机 / 更换设备 | 定时兜底失效：光猫重启后监控进程会重新运行 |
| OLT 侧重新下发业务（OMCI） | 可能覆盖 WAN/VLAN 桥接配置，插件禁用不受影响 |

**回滚插件禁用**（如需恢复）：

```sh
cd /usr/local/osgi/local/osgi/felix/bundle/plugin-area
for f in *.jar.disabled; do mv "$f" "${f%.disabled}"; done
mv /usr/data/o_ins/felix-cache.disabled /usr/data/o_ins/felix-cache   # 先停 osgid
# 或从 /usr/data/osgi_plugin_backup.tgz 恢复整个 osgi 目录
tar xzf /usr/data/osgi_plugin_backup.tgz -C /usr/local/osgi/local
```

**文件清单（便于核对）：**

- `/usr/local/osgi/local/osgi/felix/bundle/plugin-area/*.jar(.disabled)`
- `/usr/local/osgi/local/osgi/felix/bundle/plugin-area/*/plugin.cfg`
- `/usr/data/o_ins/felix-cache(.disabled)`
- `/usr/data/osgi_plugin_backup.tgz`
- `/userconfig/cfg/db_user_cfg.xml`（TR-069 等业务配置）
