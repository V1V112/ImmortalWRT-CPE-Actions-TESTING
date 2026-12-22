# 固件特性

本文档由 README 的「固件特性」章节独立而来，保留完整的功能与硬件说明。
返回 [项目 README](../README.md) 或 [文档索引](README.md)。

## 基础系统

- 使用 SquashFS rootfs，并生成 gzip 压缩镜像。
- rootfs 分区默认设置为 `1024 MB`，适合内置较多插件和 WebUI 资源。
- 启用构建日志和 ccache，便于 GitHub Actions 上排错和加速后续构建。

## LuCI 与管理界面

- 内置 LuCI Web 管理界面：`luci`、`luci-base`、`luci-ssl`。
- 内置中文语言包：`luci-i18n-base-zh-cn`。
- 内置 Argon 主题及配置页：`luci-theme-argon`、`luci-app-argon-config`。
- 内置 Carbon 主题（`luci-theme-carbon`）。上游初始化脚本会在首次安装时选用 Carbon，可在 LuCI 的「系统 → 系统 → 语言和界面」中切换。 [Carbon 主题](https://github.com/mrjoechen/luci-theme-carbon)
- 内置网页终端：`ttyd`、`luci-app-ttyd`。
- 预置多个 `/etc/config/` 配置文件，可在刷入后直接获得较完整的初始配置。

## 网络与防火墙

- 使用 Firewall4 / nftables 体系。
- 内置 nftables、NAT、flow offload、TProxy、socket match 等相关内核模块。
- 内置 `ip-full`、`tc-full`、`ethtool`、`curl`、`wget-ssl` 等常用网络工具。
- 内置 `kmod-tcp-bbr`，支持 BBR 拥塞控制。
- 内置 `kmod-sched`、`kmod-sched-core`、`kmod-sched-bpf`、`kmod-ifb`、`kmod-tun` 等流量控制和代理常用模块。
- `kmod-sched` 提供 Linux `sch_fq`，用于 `net.core.default_qdisc=fq`。注意它不是 `fq_codel` 或 `fq_pie`，也不是旧配置里容易误写的 `kmod-sched-extra`。

## QoSmate 流量整形

- 通过 GitHub Actions 的 `enable_qosmate` 布尔开关（默认 `false`）可选编译，对 m28c 和 photonicat2 都适用。关闭时不下载 QoSmate 源码、不应用翻译补丁、不内置软件包；开启时才写入 `qosmate`、`luci-app-qosmate`、`luci-i18n-qosmate-zh-cn` 并下载应用补丁。
- 开启后支持 CAKE、HFSC、HTB 与 Hybrid（HFSC+CAKE）。`kmod-sched-cake`、`kmod-sched-ctinfo`、`kmod-ifb`、`kmod-netem`、`kmod-sched-red`、`kmod-veth`、`coreutils-sleep` 等由 `qosmate` 的 `DEPENDS` 自动带入；HFSC/HTB 来自 `kmod-sched` → `kmod-sched-core`，不在 `packages.txt` 中重复列举。
- 服务默认禁用：安装后的 `/etc/config/qosmate` 中 `global.enabled` 为 `0`，需要在 LuCI 的 **网络 → QoSmate** 中填写带宽、选择队列并手动启用。
- 与 BBRv3 及 firewall4/nftables 兼容。QoSmate 使用独立的 `inet dscptag` / `inet qosmate_custom` nftables 表，不使用 iptables，也不修改 sysctl。
- **不要在启用 QoSmate 时使用流量卸载**：硬件流量卸载会绕过 qdisc；软件流量卸载只被上游视为降级兼容（SFO 模式），状态检查仍会报告 CRITICAL。应关闭 `flow_offloading` 与 `flow_offloading_hw`。
- 与 momo 透明代理没有 nft 表名和 mark 冲突，但 TProxy 连接不经过 QoSmate 默认的 forward 标记链，代理流量的 DSCP 分类会受限。完整分析见 [QOSMATE.md](QOSMATE.md)。

## BBR 与 fq 队列

OpenWrt/ImmortalWrt 默认常见队列是 `fq_codel`，但 BBR 推荐配合 Linux `fq` qdisc 使用。当前 profile 已内置：

- `kmod-tcp-bbr`：提供 BBR 拥塞控制算法。
- `kmod-sched`：提供 `sch_fq.ko`，也就是 `tc qdisc ... fq` 和 `net.core.default_qdisc=fq` 需要的内核模块。
- `tc-full`：提供完整 `tc` 工具，便于手动查看和测试 qdisc。

如果私人配置仓库中需要默认启用 BBR + fq，可放入类似配置：

```text
files/etc/sysctl.d/99-bbr.conf
```

```conf
net.ipv4.tcp_congestion_control=bbr
net.core.default_qdisc=fq
```

刷入后可用以下命令验证：

```sh
lsmod | grep sch_fq
sysctl net.ipv4.tcp_congestion_control net.core.default_qdisc
tc qdisc replace dev eth0 root fq
tc -s qdisc show dev eth0
```

如果 `tc qdisc ... fq` 提示 `Specified qdisc not found` 或 `No such file or directory`，优先检查 `kmod-sched` 是否被最终 `.config` 保留，以及 `sch_fq` 是否已加载。

## 5G 模块支持

- 面向 MT5700M / 常见 USB 5G 模块预置驱动和管理组件。
- 内置 USB 串口相关模块：`kmod-usb-serial`、`kmod-usb-serial-option`、`kmod-usb-serial-wwan`、`kmod-usb-acm`、`kmod-usb-wdm`。
- 内置多种拨号链路支持：QMI、MBIM、NCM、Huawei NCM、RNDIS、CDC ECM。
- 内置通用拨号工具：`uqmi`、`umbim`、`comgt`、`comgt-ncm`、`wwan`。
- 5G 管理插件按设备区分，共用清单只保留驱动和拨号工具：
  - M28C 编入 QModem Next：`qmodem`、`luci-app-qmodem-next`、`sms-forwarder-next` 和简体中文翻译；`qmodem-smsd`、`ubus-at-daemon`、`sms-tool_q`、`modem_scan`、`tom_modem` 等由 LuCI 应用的依赖自动选中。
  - 光影猫二代编入 `luci-app-mt5700m` 和原生传输包 `mt5700m-transport`，提供 MT5700M 状态、NCM/ECM 拨号、APN/PDP、网络与小区、短信、系统维护和 AT 终端；副屏短信和流量页面复用其 `mt5700m-read` 与缓存。
- `mt5700m-transport` 负责串口/TCP AT 与短信传输；MT5700M 插件运行时不依赖 `ubus-at-daemon`、`sms-tool_q` 或 QModem 服务。
- `luci-app-mt5700m` 与 `mt5700m-transport` 的自有代码按 Apache-2.0 发布，历史 QModem 来源及许可边界见插件仓库的 `QMODEM-NOTICE`；QModem 的许可证以上游仓库 `LICENSE` 为准。
- 两款设备都不编入已停用的旧 MT5700 AT WebServer / WebUI。
- 两款设备使用内核 `option` 驱动对 `3466:3301` 的原生匹配。实机验收需要验证模块上电、AT 串口及 NCM 或 ECM 拨号。

## DNS 与代理

- 内置 SmartDNS：`smartdns`（PikuZheng/smartdns 预编译 with_ui 包）、`luci-app-smartdns`。
- CI 构建时会优先检查 PikuZheng/smartdns 的 latest release，并分页回退查找最近发布中的最新 `smartdns_with_ui.*.aarch64.ipk`，然后更新本地包版本与 hash；如需固定当前版本，可设置 `SMARTDNS_PREBUILT_AUTO_UPDATE=0`。
- 内置 MosDNS：`mosdns`、`luci-app-mosdns`、中文语言包。
- 内置 v2ray geodata：`v2ray-geoip`、`v2ray-geosite`、`v2dat`。
- 内置 momo 透明代理相关包：`momo`、`luci-app-momo`、中文语言包。
- `files/etc/momo/`、`files/etc/mosdns/`、`files/etc/smartdns/` 中带有对应 overlay 配置和资源。

## 硬件与外设

- M28C 使用 `kmod-aic8800-sdio`，光影猫二代由上游设备定义选入 `kmod-aic8800-usb`。
- 光影猫二代额外内置 M.2 PCIe MT7922 无线网卡所需的 `kmod-mt7921e` 和 `kmod-mt7922-firmware`。
- 内置 USB 2.0 / USB 3.0 / USB 存储 / USB 网卡基础支持。
- 内置 `block-mount`，支持挂载外部存储。
- 内置 `usbutils`、`pciutils`，便于查看外设识别情况。
- 内置 `wpad-openssl`，提供较完整的 Wi-Fi 加密能力。

## 风扇与温控

光影猫二代使用上游设备树与 `kmod-photonicat-pm`，由内核温控通过 MCU 调速。真机升温和降温时，可同时记录 thermal cooling device `pcat-pm-fan` 的 `cur_state` 和 hwmon `pcat_pm_hwmon_speed_fan` 的 `fan1_input`（RPM）。

### 光影猫二代电源管理与副屏

`photonicat2` 固件默认内置 `pcat-manager`、`pcat2-display-mini` 和管理页 `luci-app-photonicat2`。每次构建都会按 `feeds/package-sources.conf` 拉取套件仓库 `main` 分支的最新提交，三个软件包使用同一份源码。编译后会校验镜像清单。开启 `upload_packages` 可同时下载单包。

刷机后进入 LuCI 的 **系统 → 光影猫二代**，可启停两个服务、查看电量和板温、设置充电上限、调整副屏亮度和短信页，以及手动翻页。

两个服务默认关闭，也可通过 SSH 逐个启用：

```sh
uci set pcat-manager.main.enabled=1
uci commit pcat-manager
/etc/init.d/pcat-manager start

uci set pcat2-display-mini.main.enabled=1
uci commit pcat2-display-mini
/etc/init.d/pcat2-display-mini start
```

`pcat-manager` 以 PMU 模式运行，可通过 `/tmp/pcat-manager.sock` 查询 `pmu-status`。副屏复用 `/usr/sbin/mt5700m-read sms-list`，收到完整应答才更新缓存。短信查询走现有 MT5700M 的锁和传输，读取周期约为一分钟。测试时核对新短信在 LuCI 和副屏的内容，并观察未读状态、发信、拨号和风扇调速。服务开关写入 UCI 后会在下次开机沿用，停用时将对应的 `enabled` 设为 `0`、提交并停止服务。

副屏复用 MT5700M 的日/月流量历史、模组状态和信号缓存。蜂窝用量按路由器时区结算，切换到有线或 Wi‑Fi 上网后仍显示 MT5700M 的记录。副屏通过 `iw` 读取正在广播的 SSID 和已关联的无线客户端。

PCat Manager 所固定提交的 `LICENSE` 文件为空。公开分发包含该包的镜像前，需确认其用户态程序的分发授权。

### M28C PWM 曲线

- M28C 上游 DTS 已声明 `pwm-fan`。
- 固件内置 `kmod-hwmon-pwmfan`。
- 仓库通过 Rockchip DTS 补丁固定默认 PWM 风扇曲线，由内核 thermal 框架自动调速，不依赖用户态风扇守护进程。
- 当前曲线按 RK3528A / M28C 接近 75℃ 时可能不稳定的情况设计，目标是在 70℃ 前进入满速风扇档，给重启临界温度留出余量。

默认温控点如下：

| 温度 | 风扇 PWM | thermal cooling state |
| --- | ---: | ---: |
| 低于 38℃ | 0 | 0 |
| 38℃ | 90 | 1 |
| 45℃ | 120 | 2 |
| 50℃ | 150 | 3 |
| 55℃ | 180 | 4 |
| 60℃ | 205 | 5 |
| 63℃ | 230 | 6 |
| 66℃ | 245 | 7 |
| 68℃ 及以上 | 255 | 8 |

每个温控点设置 3℃ 回落温差，避免风扇在边界温度频繁跳档。实际运行时可通过以下命令查看温度和风扇 cooling state：

```sh
for z in /sys/class/thermal/thermal_zone*; do
  echo "$z $(cat "$z/type" 2>/dev/null) $(cat "$z/temp" 2>/dev/null)"
done

for c in /sys/class/thermal/cooling_device*; do
  echo "$c $(cat "$c/type" 2>/dev/null) state=$(cat "$c/cur_state" 2>/dev/null)"
done
```

## eBPF / BTF 能力

- 启用内核调试信息和 BTF：`CONFIG_KERNEL_DEBUG_INFO`、`CONFIG_KERNEL_DEBUG_INFO_BTF`。
- 启用 BPF events、cgroups、cgroup BPF、XDP sockets。
- 内置 `bpftool`。
- 适合需要 eBPF、CO-RE、XDP 或高级网络调试能力的场景。
