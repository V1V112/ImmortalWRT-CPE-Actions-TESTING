# ImmortalWrt M28C 与光影猫二代 GitHub Actions 固件构建器

两个 GitHub Actions 入口使用同一套流程，每次为所选设备生成可下载的 ImmortalWrt 固件。构建合并共用配置、设备配置、第三方 feeds、本地软件包、补丁和 rootfs overlay。

## 构建目标

固定拉取 ImmortalWrt `master`，两款设备均使用该分支在 `rockchip/armv8` 下的设备定义。

| Profile | 设备 | 上游设备 ID |
| --- | --- | --- |
| `photonicat2`（默认） | 光影猫二代 | `ariaboard_photonicat2` |
| `m28c` | Widora / MangoPi M28C | `widora_mangopi-m28c` |

- 固件格式：`squashfs`
- rootfs 分区：`1024 MB`
- 镜像压缩：启用 `gzip`
- 构建缓存：启用 `ccache`

## 固件特性

### 基础系统

- 使用 SquashFS rootfs，并生成 gzip 压缩镜像。
- rootfs 分区默认设置为 `1024 MB`，适合内置较多插件和 WebUI 资源。
- 启用构建日志和 ccache，便于 GitHub Actions 上排错和加速后续构建。

### LuCI 与管理界面

- 内置 LuCI Web 管理界面：`luci`、`luci-base`、`luci-ssl`。
- 内置中文语言包：`luci-i18n-base-zh-cn`。
- 内置 Argon 主题及配置页：`luci-theme-argon`、`luci-app-argon-config`。
- 内置 Carbon 主题（`luci-theme-carbon`）。上游初始化脚本会在首次安装时选用 Carbon，可在 LuCI 的「系统 → 系统 → 语言和界面」中切换。 [Carbon 主题](https://github.com/mrjoechen/luci-theme-carbon)
- 内置网页终端：`ttyd`、`luci-app-ttyd`。
- 预置多个 `/etc/config/` 配置文件，可在刷入后直接获得较完整的初始配置。

### 网络与防火墙

- 使用 Firewall4 / nftables 体系。
- 内置 nftables、NAT、flow offload、TProxy、socket match 等相关内核模块。
- 内置 `ip-full`、`tc-full`、`ethtool`、`curl`、`wget-ssl` 等常用网络工具。
- 内置 `kmod-tcp-bbr`，支持 BBR 拥塞控制。
- 内置 `kmod-sched`、`kmod-sched-core`、`kmod-sched-bpf`、`kmod-ifb`、`kmod-tun` 等流量控制和代理常用模块。
- `kmod-sched` 提供 Linux `sch_fq`，用于 `net.core.default_qdisc=fq`。注意它不是 `fq_codel` 或 `fq_pie`，也不是旧配置里容易误写的 `kmod-sched-extra`。

### BBR 与 fq 队列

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

### 5G 模块支持

- 面向 MT5700M / 常见 USB 5G 模块预置驱动和管理组件。
- 内置 USB 串口相关模块：`kmod-usb-serial`、`kmod-usb-serial-option`、`kmod-usb-serial-wwan`、`kmod-usb-acm`、`kmod-usb-wdm`。
- 内置多种拨号链路支持：QMI、MBIM、NCM、Huawei NCM、RNDIS、CDC ECM。
- 内置通用拨号工具：`uqmi`、`umbim`、`comgt`、`comgt-ncm`、`wwan`。
- 内置 `luci-app-mt5700m`，统一提供 MT5700M 状态、NCM/ECM 拨号、APN/PDP、网络与小区、短信、系统维护和 AT 终端。
- 同时编入自有原生传输包 `mt5700m-transport`，负责串口/TCP AT 与短信传输；插件运行时不依赖 `ubus-at-daemon`、`sms-tool_q` 或 QModem 服务。
- 两个软件包的自有代码按 Apache-2.0 发布；历史 QModem 来源及许可边界见插件仓库的 `QMODEM-NOTICE`。
- 两款设备使用内核 `option` 驱动对 `3466:3301` 的原生匹配。实机验收需要验证模块上电、AT 串口及 NCM 或 ECM 拨号。

### DNS 与代理

- 内置 SmartDNS：`smartdns`（PikuZheng/smartdns 预编译 with_ui 包）、`luci-app-smartdns`。
- CI 构建时会优先检查 PikuZheng/smartdns 的 latest release，并分页回退查找最近发布中的最新 `smartdns_with_ui.*.aarch64.ipk`，然后更新本地包版本与 hash；如需固定当前版本，可设置 `SMARTDNS_PREBUILT_AUTO_UPDATE=0`。
- 内置 MosDNS：`mosdns`、`luci-app-mosdns`、中文语言包。
- 内置 v2ray geodata：`v2ray-geoip`、`v2ray-geosite`、`v2dat`。
- 内置 momo 透明代理相关包：`momo`、`luci-app-momo`、中文语言包。
- `files/etc/momo/`、`files/etc/mosdns/`、`files/etc/smartdns/` 中带有对应 overlay 配置和资源。

### 硬件与外设

- M28C 使用 `kmod-aic8800-sdio`，光影猫二代由上游设备定义选入 `kmod-aic8800-usb`。
- 光影猫二代额外内置 M.2 PCIe MT7922 无线网卡所需的 `kmod-mt7921e` 和 `kmod-mt7922-firmware`。
- 内置 USB 2.0 / USB 3.0 / USB 存储 / USB 网卡基础支持。
- 内置 `block-mount`，支持挂载外部存储。
- 内置 `usbutils`、`pciutils`，便于查看外设识别情况。
- 内置 `wpad-openssl`，提供较完整的 Wi-Fi 加密能力。

### 风扇与温控

光影猫二代使用上游设备树与 `kmod-photonicat-pm`，由内核温控通过 MCU 调速。真机升温和降温时，可同时记录 thermal cooling device `pcat-pm-fan` 的 `cur_state` 和 hwmon `pcat_pm_hwmon_speed_fan` 的 `fan1_input`（RPM）。

#### 光影猫二代电源管理与副屏

`photonicat2` 固件默认内置 `pcat-manager`、`pcat2-display-mini` 和管理页 `luci-app-photonicat2`。两个服务使用固定的上游提交，LuCI 管理页在构建时按 `feeds/package-sources.conf` 从独立仓库拉取源码。编译后会校验镜像清单。开启 `upload_packages` 可同时下载单包。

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

#### M28C PWM 曲线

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

### eBPF / BTF 能力

- 启用内核调试信息和 BTF：`CONFIG_KERNEL_DEBUG_INFO`、`CONFIG_KERNEL_DEBUG_INFO_BTF`。
- 启用 BPF events、cgroups、cgroup BPF、XDP sockets。
- 内置 `bpftool`。
- 适合需要 eBPF、CO-RE、XDP 或高级网络调试能力的场景。

## 快速使用

1. 将本仓库推送到自己的 GitHub 仓库。
2. 打开仓库页面的 `Actions`。
3. 选择任一 ImmortalWrt 固件编译工作流，并点击 `Run workflow`（运行工作流）。
4. 在 `profile` 中选择设备。默认是 `photonicat2`，也可选择 `m28c`。
5. 等待编译完成后，在本次工作流的 `Artifacts`（构建产物）中下载固件。

产物名称类似：

```text
immortalwrt-<run_number>-<profile>-master
```

产物内容：

- `targets/rockchip/armv8/` 包含固件镜像、`profiles.json`、manifest、buildinfo 和 sha256sums。上传前核对设备 ID、板级兼容 ID、sysupgrade 镜像文件名和 SHA256。
- `immortalwrt.commit` 记录本次构建实际检出的 ImmortalWrt 提交 SHA，步骤日志和 Actions 摘要会显示同一 SHA。
- `config.build`：本次编译使用的最终 `.config`。
- `packages/`：仅当运行工作流时启用 `upload_packages` 才会上传。

## 工作流参数

| 参数 | 说明 |
| --- | --- |
| `profile` | 选择 `photonicat2`（默认）或 `m28c` |
| `custom_config_repo` | 可选私人 OpenWrt 配置仓库 URL；留空则只使用本地 `files` |
| `custom_config_branch` | 私人配置仓库分支、标签或可拉取引用，默认 `main` |
| `custom_config_required` | 私人配置仓库拉取失败时是否直接终止构建 |
| `extra_feeds` | 临时追加 OpenWrt feed，每行一个 `src-git` 配置 |
| `extra_packages` | 临时追加或禁用软件包，包名前加 `-` 表示禁用 |
| `extra_config` | 临时追加原始 Kconfig 配置行 |
| `upload_packages` | 是否额外上传 `bin/packages` |
| `verbose_fallback` | 编译失败后是否用 `make -j1 V=s` 重新输出详细日志 |
| `enable_wifi_init_fix` | 修复光影猫二代 WiFi 初始化，默认启用。优先在 MT7922 创建单个 5 GHz 热点，缺卡时回退到 AIC8800，默认国家代码为 `CN` |
| `enable_bbrv3` | 是否启用本仓库内置 BBRv3 补丁；禁用时使用 ImmortalWrt 默认 BBR v1 |

## 仓库结构

```text
.
|-- .github/workflows/             # GitHub Actions 编译流程
|   |-- build-immortalwrt.yml
|   `-- build-immortalwrt-with-private-config.yml
|-- configs/                       # 额外 Kconfig 配置
|   `-- custom.config
|-- docs/                          # 补充维护文档
|-- feeds/                         # 第三方 feed 和单包源码声明
|   |-- custom.feeds
|   |-- package-sources.conf
|   `-- third-party.feeds
|-- files/                         # rootfs overlay，内容会进入固件根目录
|   |-- etc/
|   |-- usr/bin/
|   `-- www/
|-- local-packages/                # 本地 OpenWrt 软件包源码
|-- patches/
|   |-- common/                    # 通用补丁，包括 BBRv3
|   |-- m28c/                      # M28C 专用补丁
|   `-- photonicat2/               # 光影猫二代专用补丁目录
|-- profiles/
|   |-- common/                    # 共用构建选项与软件包
|   |-- m28c/                      # M28C 目标与软件包
|   `-- photonicat2/               # 光影猫二代目标与软件包
|-- scripts/                       # 工作流调用的辅助脚本
|-- .gitattributes
|-- .gitignore
`-- README.md
```

### `.github/workflows/`

保存 GitHub Actions 编译流程。

- `build-immortalwrt.yml`：主工作流，也是唯一的实际构建实现。负责检查设备选项、释放磁盘空间、安装依赖、拉取 ImmortalWrt `master` 并记录提交 SHA、恢复 `dl` 与 `ccache` 缓存、合并 feeds、准备软件包、应用补丁、注入 overlay、生成 `.config`、下载源码、编译固件并上传构建产物。
- `build-immortalwrt-with-private-config.yml`：兼容入口。它保留“支持私人配置仓库”的手动运行入口，但内部调用 `build-immortalwrt.yml`，避免维护两份构建步骤。
- `validate.yml`：轻量校验工作流。运行 Bash 语法检查、ShellCheck、`/usr/bin` overlay、双设备 MT5700M 配置、补丁隔离、镜像型号校验和 SmartDNS 更新测试。

### `configs/`

保存额外 Kconfig 配置。

- `custom.config`：追加到 profile 配置之后的原始 `.config` 片段。适合放无法写成软件包名的配置项。

### `docs/`

保存补充维护文档。

- `MAINTENANCE.md`：项目维护说明和后续记录入口。

### `feeds/`

保存第三方源码来源声明。

- `third-party.feeds`：项目默认启用的 OpenWrt feed。
- `custom.feeds`：个人追加或后期维护的 OpenWrt feed。
- `package-sources.conf`：单包源码仓库列表，不走 OpenWrt feeds 机制，直接克隆后放入 ImmortalWrt 源码树。

`third-party.feeds` 和 `custom.feeds` 会被 `scripts/add-feeds.sh` 合并到上游 `feeds.conf.default`。`package-sources.conf` 会被 `scripts/prepare-packages.sh` 处理。

### `files/`

保存 rootfs overlay。这里的路径会映射到固件根目录。

- `files/etc/config/`：可用于预置网络、防火墙、LuCI、SmartDNS、MosDNS、momo、ttyd 等 UCI 配置。
- `files/etc/momo/`：momo 运行目录、缓存和 WebUI 资源。
- `files/etc/mosdns/`：MosDNS 相关配置和资源。
- `files/etc/smartdns/`：SmartDNS 相关配置。
- `files/etc/sysctl.d/`：系统内核参数配置。
- `files/usr/bin/`：注入到固件 `/usr/bin/` 的可执行文件。普通文件会自动加执行权限；目录或压缩包会扫描并挑选 arm64 / aarch64 Linux 可执行文件。
- `files/www/luci-static/`：Web 静态资源覆盖或补充。

示例映射：

```text
files/etc/config/network  ->  /etc/config/network
files/usr/bin/example     ->  /usr/bin/example
files/www/luci-static/x   ->  /www/luci-static/x
```

### `local-packages/`

保存本地 OpenWrt 软件包源码。工作流会复制到 ImmortalWrt 源码目录的 `package/local/`。

当前包含：

- `luci-app-fancontrol-main/`：风扇控制程序和 LuCI 页面源码，当前默认不编入固件。
- `mt5700webui-openwrt-server-main/`：已停用的旧 MT5700 AT WebServer / WebUI，仅保留作历史参考；目录内的 `.disabled` 会阻止构建脚本复制它。

支持的目录结构：

```text
local-packages/<package-name>/Makefile
local-packages/<collection>/<package-name>/Makefile
```

在顶层包目录或集合目录放置 `.disabled`，可阻止它被复制，并清理复用构建树中的同名旧副本。

在 `profiles/common/packages.txt` 或所选设备的 `packages.txt` 中添加包名可将该包编入固件。

### `patches/`

每次构建读取 `patches/common/` 和所选设备的补丁目录。两类补丁按各自的构建阶段生效。

- `patches/common/openwrt/*.patch` 和 `patches/<profile>/openwrt/*.patch` 是直接作用于 ImmortalWrt 源码树的补丁。脚本按通用、设备的顺序在 `make defconfig` 前执行 `patch -p1`。M28C 风扇曲线补丁位于 `patches/m28c/openwrt/`。
- `patches/common/bbrv3/` 保存通用 BBRv3 内核补丁。启用时，在 `make defconfig` 后选择与内核版本相符的补丁集，交由 ImmortalWrt 的内核准备流程应用。
- `patches/photonicat2/wifi-init/openwrt/` 保存可选的光影猫二代 WiFi 初始化补丁。

### `profiles/`

- `profiles/common/target.config` 设置共用平台、固件格式、rootfs 大小、ccache 和 eBPF/BTF 等构建选项。
- `profiles/common/packages.txt` 设置共用软件包，包括 MT5700M 所需的串口、NCM/ECM 驱动、LuCI 管理、简体中文翻译和原生传输包。
- `profiles/<profile>/target.config` 选择单一上游设备，`profiles/<profile>/packages.txt` 可追加或覆盖共用软件包。

### `scripts/`

保存工作流调用的脚本。

- `common.sh`：公共函数，如日志、错误退出、路径检测。
- `add-feeds.sh`：合并 `feeds/*.feeds` 和工作流的 `extra_feeds`，并跳过重复 feed。
- `prepare-packages.sh`：克隆 `package-sources.conf` 中的单包源码，复制 `local-packages/` 中的本地包，并移除上游冲突包。
- `stage-kernel-patches.sh` 应用通用和所选设备的 ImmortalWrt 源码树补丁。
- `stage-bbrv3-patches.sh` 放置所用内核版本对应的 BBRv3 补丁。
- `validate-build.sh` 核对 `make defconfig` 后的设备和关键软件包，以及上传前的镜像型号和 SHA256。
- `stage-overlay.sh`：把 `files/` 注入 ImmortalWrt 的 rootfs overlay，并特殊处理 `files/usr/bin/`。
- `overlay-bin-common.sh`：`stage-overlay.sh` 和 `fetch-custom-config.sh` 共享的 `/usr/bin` 二进制、脚本和压缩包识别逻辑。
- `generate-config.sh` 按通用配置、设备配置、`extra_packages`、`configs/custom.config`、`extra_config` 的顺序合并，后面的配置可覆盖前面的同名项。

## 修改软件包

两款设备共用的软件包写入 `profiles/common/packages.txt`。设备专用的软件包写入 `profiles/<profile>/packages.txt`。

下面是三个可用的写法。

```text
luci-app-example
-luci-app-unwanted
+luci-app-explicit
```

含义：

- `luci-app-example`：启用该软件包。
- `-luci-app-unwanted`：禁用该软件包。
- `+luci-app-explicit`：显式启用该软件包。

临时测试可以在运行 GitHub Actions 时填写 `extra_packages`，格式相同。

如果需要追加原始 Kconfig 行，可以写入：

```text
configs/custom.config
```

也可以在工作流的 `extra_config` 中临时追加。

## 添加第三方源码

### 添加 OpenWrt feed

长期默认 feed 写入：

```text
feeds/third-party.feeds
```

个人维护或临时实验 feed 写入：

```text
feeds/custom.feeds
```

格式：

```text
src-git myfeed https://github.com/example/openwrt-packages.git;main
```

### 添加单包源码仓库

单包仓库写入：

```text
feeds/package-sources.conf
```

格式：

```text
<name> <repo-url> <ref> <destination-dir> <source-subdir>
```

`ref` 可写分支、标签或完整 40 位 commit SHA；`source-subdir` 可指向目录或单个文件。同一仓库和引用出现多次时，准备脚本只克隆一次。

当前默认单包源码：

- `mosdns`：`https://github.com/sbwml/luci-app-mosdns.git`
- `v2ray-geodata`：`https://github.com/sbwml/v2ray-geodata.git`
- `momo`：`https://github.com/nikkinikki-org/OpenWrt-momo.git`
- `mt5700m`：从 `https://github.com/V1V112/luci-app-mt5700m.git` 的 `main` 分支提取 `luci-app-mt5700m/`，复制到 `package/custom/luci-app-mt5700m/`。
- `mt5700m-transport`：复用同一仓库和分支，提取 `mt5700m-transport/`，复制到 `package/custom/mt5700m-transport/`。
- `luci-app-photonicat2` 使用 `v1.1.0` 标签的源码，放在 `package/custom/luci-app-photonicat2/` 下编译。[光影猫二代 LuCI 仓库](https://github.com/V1V112/luci-app-photonicat2)

## 本地调试参考

GitHub Actions 中的主要构建步骤等价于：

```bash
profile=photonicat2 # 也可选 m28c
export PROJECT_DIR="$PWD"
export OPENWRT_DIR="$PROJECT_DIR/workdir/immortalwrt-$profile"
git clone --depth=1 --single-branch --branch master https://github.com/immortalwrt/immortalwrt.git "$OPENWRT_DIR"
git -C "$OPENWRT_DIR" rev-parse HEAD

chmod +x scripts/*.sh
scripts/add-feeds.sh "$OPENWRT_DIR"
cd "$OPENWRT_DIR"
./scripts/feeds update -a
./scripts/feeds install -a
cd "$PROJECT_DIR"

scripts/prepare-packages.sh "$OPENWRT_DIR"
scripts/apply-compile-optimizations.sh "$OPENWRT_DIR"
ENABLE_WIFI_INIT_FIX=true scripts/stage-kernel-patches.sh "$OPENWRT_DIR" "$profile"
scripts/prepare-overlay.sh "$OPENWRT_DIR"
scripts/generate-config.sh "$OPENWRT_DIR" "profiles/$profile"
make -C "$OPENWRT_DIR" defconfig
scripts/validate-build.sh config "$OPENWRT_DIR" "$profile"
scripts/stage-bbrv3-patches.sh "$OPENWRT_DIR" # 对应工作流的 enable_bbrv3=true

make -C "$OPENWRT_DIR" download -j"$(nproc)"
make -C "$OPENWRT_DIR" -j"$(nproc)"
scripts/validate-build.sh images "$OPENWRT_DIR" "$profile"
```

## 常见维护入口

- 默认软件包维护在 `profiles/common/packages.txt` 及各设备的 `packages.txt`。
- 固件格式维护在 `profiles/common/target.config`，设备选择维护在 `profiles/<profile>/target.config`。
- 添加个人 feed：编辑 `feeds/custom.feeds`。
- 添加单包源码仓库：编辑 `feeds/package-sources.conf`。
- 添加本地 OpenWrt 包：放入 `local-packages/`。
- 覆盖系统配置文件：放入 `files/etc/`。
- 添加可执行文件：放入 `files/usr/bin/`。
- 添加 Web 静态资源：放入 `files/www/`。
- 通用源码树补丁放在 `patches/common/openwrt/`，设备专用源码树补丁放在 `patches/<profile>/openwrt/`。
- 追加原始 Kconfig：编辑 `configs/custom.config`。

## 参考项目

- ImmortalWrt: https://github.com/immortalwrt/immortalwrt
- Momo: https://github.com/nikkinikki-org/OpenWrt-momo
- MosDNS: https://github.com/sbwml/luci-app-mosdns
- MT5700M Manager: https://github.com/V1V112/luci-app-mt5700m
- Fan Control: https://github.com/rockjake/luci-app-fancontrol
