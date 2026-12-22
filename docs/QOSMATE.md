# QoSmate 集成与兼容性

QoSmate 是基于 nftables DSCP 标记与 `tc` 队列的 QoS 流量整形工具。本项目通过
GitHub Actions 的 `enable_qosmate` 布尔开关（默认 `false`）把它作为两个
Rockchip / ARM64 设备 profile（`photonicat2` 与 `m28c`）的**可选编译内容**。
开关只决定是否编入固件；编入后 QoS 服务仍默认禁用，由用户通过 LuCI 手动配置并启用。

返回 [项目 README](../README.md) 或 [文档索引](README.md)。

## 编译开关

| 开关 | 行为 |
| --- | --- |
| `enable_qosmate=true` | 下载 `qosmate` 与 `luci-app-qosmate` 源码，应用简体中文翻译补丁，在 `.config` 中选中 `qosmate`、`luci-app-qosmate`、`luci-i18n-qosmate-zh-cn`，并自动带入依赖。 |
| `enable_qosmate=false`（默认，未指定同此） | 不下载 QoSmate 专用源码，不应用翻译补丁，三个入口包均写入 `# ... is not set`，并清理复用构建树中的 QoSmate 源码、编译产物和 package 元数据缓存。 |

开关通过工作流顶层 `ENABLE_QOSMATE` 环境变量传到 `scripts/prepare-packages.sh`、
`scripts/generate-config.sh` 和 `scripts/validate-build.sh`；两个设备 profile 使用同一套逻辑。
其他软件包独立需要的 `firewall4`、`kmod-sched`、`kmod-ifb` 等依赖仍留在
`profiles/common/packages.txt`，不随开关移除。

## 版本与源码

| 软件包 | 上游仓库 | ref | 检查时 main 提交（2026-12-23） |
| --- | --- | --- | --- |
| `qosmate` | <https://github.com/hudra0/qosmate> | `main` | `b717f1ed99bd24b5b8300c51d86bb8cc29d736bd` |
| `luci-app-qosmate` | <https://github.com/hudra0/luci-app-qosmate> | `main` | `4f4bc567427b8679c750c5c7ceb85a5d0df9e95a` |

两个单包仓库在 `feeds/package-sources.conf` 中声明并跟踪 `main` 分支最新源码，
不固定标签；由 `scripts/prepare-packages.sh` 克隆到 `package/custom/qosmate` 与
`package/custom/luci-app-qosmate`，沿用项目现有的第三方源码包流程。每次构建以当时
`main` 的实际提交为准，表中最后一列仅记录检查时的提交。上游许可证为
GPL-3.0-or-later。只有在 `enable_qosmate=true` 时才会执行这一步；关闭时跳过这两个
条目，并删除上次开启可能留下的源码、`build_dir`、`staging_dir`、`bin` 及
package 元数据缓存。

上游 `luci-app-qosmate` 当前 `main` 自带 `po/zh_Hans/qosmate.po`，但它的手写 Makefile
没有生成 LuCI 翻译包。`patches/common/qosmate/luci-app-qosmate-zh-cn.patch` 在克隆后
仅在开关开启时补上 `luci-i18n-qosmate-zh-cn`，详见下文“简体中文界面”。

## 编入的软件包

`profiles/common/packages.txt` 不默认列出 QoSmate。`scripts/generate-config.sh` 在
`ENABLE_QOSMATE=true` 时写入以下三个入口包；关闭或未指定时写入对应的
`# CONFIG_PACKAGE_... is not set`：

```text
qosmate
luci-app-qosmate
luci-i18n-qosmate-zh-cn
```

其余依赖由 `qosmate` 与 `luci-app-qosmate` 的 `DEPENDS` 自动带入，没有在
`packages.txt` 里重复列举：

- `qosmate`：`firewall4`、`kmod-sched`、`ip-full`、`kmod-veth`、`tc-full`、
  `kmod-netem`、`kmod-sched-ctinfo`、`kmod-ifb`、`kmod-sched-cake`（CAKE）、
  `kmod-sched-red`、`coreutils-sleep`。
- `luci-app-qosmate`：`qosmate`、`luci-base`、`luci-lib-jsonc`、`lua`、`jq`。
- `luci-i18n-qosmate-zh-cn`：`luci-app-qosmate`，并由 `PKG_BUILD_DEPENDS` 构建
  `luci-base/host` 以取得 `po2lmo`。

### CAKE 与 HFSC 的模块来源

- CAKE：`kmod-sched-cake`（`CONFIG_NET_SCH_CAKE`）提供 `sch_cake.ko`。
- HFSC（及 HTB）：`kmod-sched` 依赖 `kmod-sched-core`，后者包含
  `CONFIG_NET_SCH_HFSC` / `CONFIG_NET_SCH_HTB` 等核心调度器。
- HFSC 默认子队列 `fq_codel` 在 ImmortalWrt Rockchip 6.18 的 generic 配置里为
  `CONFIG_NET_SCH_FQ_CODEL=y` 内建；`kmod-netem`、`kmod-sched-red` 提供可选的
  `netem` / `red` 叶子队列。
- DSCP 还原与下载整形需要 `kmod-sched-ctinfo` 与 `kmod-ifb`；完整 `ip`/`tc`
  命令来自 `ip-full` / `tc-full`；nftables 及 fw4 模块由 `firewall4` 带入。
- 这些 kmod 定义在 ImmortalWrt master（集成时提交
  `78eb1c4aeb24ef3f48676a682255beb7fa31bc8b`，Rockchip `KERNEL_PATCHVER:=6.18`）
  的 `package/kernel/linux/modules/netsupport.mk` 中存在；`kmod-sched-core` 的
  `SCHED_MODULES_CORE` 包含 `sch_hfsc`、`sch_htb`。

## 简体中文界面

`patches/common/qosmate/luci-app-qosmate-zh-cn.patch` 只做两件事：

1. 增加 `PKG_BUILD_DEPENDS:=luci-base/host`，使用 LuCI feed 的 `po2lmo`；
2. 增加 `luci-i18n-qosmate-zh-cn` 子包，把上游 `po/zh_Hans/qosmate.po` 编译安装到
   `/usr/lib/lua/luci/i18n/qosmate.zh-cn.lmo`。

翻译子包和 LuCI feed 的 `luci.mk` 一样使用 `HIDDEN:=1`，没有 Kconfig prompt，
因此同时设置 `DEFAULT:=LUCI_LANG_zh_Hans||(ALL&&m)`，让项目已有的
`CONFIG_LUCI_LANG_zh_Hans=y` 在 `make defconfig` 时选中它。只把
`CONFIG_PACKAGE_luci-i18n-qosmate-zh-cn=y` 写进初始 `.config` 不够：无 prompt
且无 default 的隐藏符号会被 `make defconfig` 丢弃。

LuCI 的 i18n 加载器会读取 `/usr/lib/lua/luci/i18n/*.zh-cn.lmo`。项目本身已设置
`CONFIG_LUCI_LANG_zh_Hans=y` 并内置 `luci-i18n-base-zh-cn`，所以简体中文界面的
全局语言设置已经具备。补丁不改变上游的安装路径、服务默认值或运行逻辑。若更新
`feeds/package-sources.conf` 的 QoSmate ref，需要按
[patches/common/qosmate/README.md](../patches/common/qosmate/README.md) 的说明重新
验证或重新生成补丁；如果上游改用 `luci.mk` 自动生成翻译包，则删除该补丁并避免重复
定义同名翻译包。

## 默认禁用与启用

上游 `qosmate` 的安装规则在复制 `/etc/config/qosmate` 后用 `sed` 把
`config global` 中的 `option enabled '1'` 改成 `'0'`；`autorate.enabled` 的上游
默认值也是 `0`。`UPD_CHANNEL="package"` 时 `/etc/init.d/qosmate start_service` 首先
检查 `qosmate.global.enabled`，不是 `1` 就直接返回，因此开机、firewall reload 或
旧 hotplug 都不会启用整形。

启用入口是 LuCI 的 **网络 → QoSmate**：在 Settings 中填写 WAN、上下行带宽，选择
CAKE 或 HFSC（另有 HTB、Hybrid 选项），保存后手动启用。LuCI 在 package 模式下调用
`activate` 来启用并启动服务。命令行等价操作（仅在用户确认后使用）：

```sh
uci set qosmate.global.enabled=1
uci commit qosmate
/etc/init.d/qosmate activate
```

## 兼容性检查

以下是针对上游 `main` 源码（2026-12-23 检查时的提交）、本项目现有配置与 ImmortalWrt master（2026-12-15）的
静态检查结论；涉及真实网络路径的项目仍需在设备上验证。

| 项目 | 结论 | 依据与注意事项 |
| --- | --- | --- |
| BBR v3 | 兼容 | BBR 是 TCP 拥塞控制（`net/ipv4/tcp_bbr.c`），QoSmate 是 qdisc/DSCP 标记；BBRv3 补丁不修改 `net/sched`，QoSmate 也不写任何 `sysctl` / `tcp_congestion_control` / `default_qdisc`。BBRv3 构建启用后 QoSmate 可同时使用；QoSmate 会在 WAN 上换掉默认 qdisc。 |
| firewall4 / nftables | 兼容 | `qosmate` 依赖 `firewall4`。它只新建自己的 `inet dscptag`、`inet qosmate_custom` 表，并把规则写入 fw4 的 `/usr/share/nftables.d/ruleset-post/dscptag.nft` include 后 `nft -f`；不写 `/etc/config/firewall`，不使用 iptables。 |
| 软件流量卸载 | 不推荐；上游提供降级兼容 | `qosmate.sh` 检测 `firewall.@defaults[0].flow_offloading=1` 时会启用 SFO 兼容分支（egress `ctinfo` filter、DSCP u32 过滤），但 `qosmate status` 的 health_check 仍标记为 CRITICAL。上游文档/论坛建议使用 QoSmate 时关闭软件流量卸载；动态规则与部分 counters 会受限。 |
| 硬件流量卸载 | 不兼容 | 硬件 flowtable 会绕过 `tc` / qdisc，QoSmate 无法整形。使用 QoSmate 前应把 `firewall.@defaults[0].flow_offloading_hw` 设为 `0`（目前项目默认不会启用任何流量卸载）。 |
| momo 透明代理 | 可以共存，但代理流量的分类受限 | 两者不共享 nft 表名：momo 使用 `inet momo`、`meta mark` 和 fwmark/路由表（默认 `0x80`/`0x81`），QoSmate 只使用 `ct mark`，标记空间不冲突。**但** TProxy 在 prerouting 把连接重定向到本机代理，代理出站是本地 OUTPUT 流量，不经过 QoSmate 默认的 `NFT_HOOK=forward` DSCP 标记/分类链；WAN/ifb 上的根 qdisc 仍会整形，但代理连接一般落在默认类，按 DSCP 的规则对代理连接不生效。momo 的 `bypass_dscp` 也在 prerouting，早于 QoSmate 的 forward 标记，不能靠它补救新标记的 DSCP。使用 TProxy 时需要把这一路径差异纳入配置并在实机上查 `tc -s qdisc` / `nft list table inet dscptag` 的计数；不要同时启用流量卸载。 |

检查流量卸载状态：

```sh
uci -q get firewall.@defaults[0].flow_offloading
uci -q get firewall.@defaults[0].flow_offloading_hw
```

检查 QoSmate 状态与队列（WAN 换成实际接口）：

```sh
/etc/init.d/qosmate status
nft list table inet dscptag
tc -s qdisc show dev <WAN>
```

## 编译期校验

`scripts/validate-build.sh config` 依据 `ENABLE_QOSMATE` 校验：开启时要求
`CONFIG_PACKAGE_qosmate=y`、`CONFIG_PACKAGE_luci-app-qosmate=y` 和
`CONFIG_PACKAGE_luci-i18n-qosmate-zh-cn=y`；关闭或未指定时要求三个包都没有被选中。
`validate-build.sh images` 还按同一开关核对最终 manifest：开启时三包必须都在 manifest，
关闭时不得出现。`tests/test-qosmate-integration.sh` 覆盖 m28c / photonicat2 与
开启 / 关闭四种组合，并检查生成配置、校验失败分支、manifest、源码克隆、翻译补丁，
以及关闭开关时对复用构建树的残留清理。

更新 QoSmate：

1. 确认 `feeds/package-sources.conf` 中两个条目仍为 `main`（当前默认就是最新源码）；
2. 确认上游 `qosmate` 的 `DEPENDS` 与 `REQUIRED_PACKAGES` 是否新增依赖；
3. 在新的 `luci-app-qosmate/Makefile` 上重新生成翻译补丁（若上游已自带翻译则删除）；
4. 运行 `scripts/run-checks.sh`，再触发一次完整固件构建确认 `make defconfig` 与
   打包成功。

## 上游参考

- [hudra0/qosmate](https://github.com/hudra0/qosmate)
- [hudra0/luci-app-qosmate](https://github.com/hudra0/luci-app-qosmate)
- [OpenWrt firewall4](https://github.com/openwrt/firewall4)
- [OpenWrt-momo](https://github.com/nikkinikki-org/OpenWrt-momo)
