# SG350H 原厂固件：屏蔽运营商监控与远程管理组件

适用于 **中兴 SG350H（ZX279133 / ZXIC）中国移动定制原厂固件**（已验证：Linux 4.19.136，湖南地区），
目的是在保留原厂拨号/桥接/语音能力的前提下，关闭光猫内置的运营商插件与远程管理通道：

- **Java OSGi 运营商插件**：`andlink`、`appcore`、`cmccdpi`（家宽 DPI）、`wuyougateway`、`speedtest`
- **TR-069 远程管理**：ACS 上报与连接请求
- **原生运营商守护进程**：`starnet`（l7-audit / wifidog 审计）、`ctsgw_proxyd`（远程代理）

核心思路：

1. 通过 Telnet 的 `csp` 用户 + 临时 root 提权（`/etc/passwd` 可写），在设备上把持久分区（JFFS2）里的插件 jar 改名、预装清单清零、移走 felix 缓存 —— **重启后仍然有效**；
2. 在 Web 后台把 TR-069 的 ACS 地址改为不可达地址并关闭周期上报 —— **重启后仍然有效**；
3. 对 rootfs（initramfs）里的 `starnet / ctsgw_proxyd / osgid / java` 用 `kill -STOP` 冻结 —— **重启后会复活**，因此提供一个主路由定时守护脚本 `scripts/ont_guard.sh`，光猫每次重启后约 1 分钟内自动重新冻结。

> 光猫 rootfs 是内存镜像，`/etc`、`/bin` 每次重启重建，且 `rcS` 不会执行任何持久分区里的脚本，所以**光猫自身无法持久化开机自启**；这是需要一台常开主路由做兜底的原因。详见 `docs/stock-debloat.md`。

## 仓库内容

| 路径 | 说明 |
|---|---|
| `docs/stock-debloat.md` | 完整原理、手工操作步骤、验证方法、重启后的行为与边界 |
| `scripts/ont_guard.sh` | 放在主路由（OpenWrt/ImmortalWrt）上的守护脚本，配合 crontab 每分钟执行；光猫重启后自动登录 Telnet 并冻结监控进程 |

## 使用方式

1. 先按 `docs/stock-debloat.md` 在光猫上完成插件禁用、TR-069 关闭与进程冻结；
2. 把 `scripts/ont_guard.sh` 上传到你的主路由（如 `/root/ont_guard.sh`），**修改文件顶部的光猫地址与 Telnet 账号密码**；
3. 在主路由的 `/etc/crontabs/root` 加一行并重载 cron：

```sh
* * * * * /root/ont_guard.sh >/dev/null 2>&1
```

## 说明与免责声明

- 仅在 **你自己的设备** 上使用；请先备份分区、确认可随时恢复原厂。
- 不同软件版本/省份的固件，插件名、字段名可能略有差异，操作前先核对。
- 恢复出厂、重切地区、刷固件、运营商远程升级都会回滚部分或全部改动；重新配置后即可恢复守护。
- 仓库内不包含任何固件镜像、参数标签（paramtag）、宽带账号、PON 序列号/密码等敏感数据。
