# 仓库结构说明

本文档说明仓库各目录、工作流与脚本的职责。README 保留整体目录树，
这里提供逐项说明。返回 [项目 README](../README.md) 或 [文档索引](README.md)。

## `.github/workflows/`

保存 GitHub Actions 编译与巡检流程。

- `build-immortalwrt.yml`：主工作流，也是唯一的实际构建实现。负责检查设备选项、释放磁盘空间、安装依赖、拉取 ImmortalWrt `master` 并记录提交 SHA、恢复 `dl` 与 `ccache` 缓存、合并 feeds、准备软件包、应用补丁、注入 overlay、生成 `.config`、下载源码、编译固件并上传构建产物。
- `build-immortalwrt-with-private-config.yml`：兼容入口。它保留“支持私人配置仓库”的手动运行入口，但内部调用 `build-immortalwrt.yml`，避免维护两份构建步骤。
- `upstream-compat.yml`：每周一次的上游兼容性巡检。克隆 ImmortalWrt master，部署 BBRv3 补丁并运行完整内核预检；也可在 Actions 页面手动触发。
- `validate.yml`：轻量校验工作流。安装 ShellCheck 和 actionlint 后，调用 `scripts/run-checks.sh` 执行统一校验。

## `configs/`

保存额外 Kconfig 配置和构建期密钥映射。

- `custom.config`：追加到 profile 配置之后的原始 `.config` 片段。适合放无法写成软件包名的配置项。
- `build-secrets.conf`：构建期密钥占位符映射，格式为 `环境变量名|overlay 相对路径|占位符`。真实值来自 Actions Secret 或本地环境变量，由 `scripts/inject-secrets.sh` 在 overlay 合并后注入，不会提交到仓库。

## `docs/`

保存补充维护文档。

- `README.md`：文档索引，区分现行文档和历史文档。
- `MAINTENANCE.md`：项目维护说明和目录职责。
- `archive/`：v1.1.0 及更早阶段的历史文档，不再随仓库更新。

## `feeds/`

保存第三方源码来源声明。

- `third-party.feeds`：项目默认启用的 OpenWrt feed。
- `custom.feeds`：个人追加或后期维护的 OpenWrt feed。
- `package-sources.conf`：单包源码仓库列表，不走 OpenWrt feeds 机制，直接克隆后放入 ImmortalWrt 源码树。

`third-party.feeds` 和 `custom.feeds` 会被 `scripts/add-feeds.sh` 合并到上游 `feeds.conf.default`。`package-sources.conf` 会被 `scripts/prepare-packages.sh` 处理。

## `files/`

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

## `local-packages/`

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

## `patches/`

每次构建读取 `patches/common/` 和所选设备的补丁目录。不同类型补丁按各自的构建阶段生效。

- `patches/common/openwrt/*.patch` 和 `patches/<profile>/openwrt/*.patch` 是直接作用于 ImmortalWrt 源码树的补丁。脚本按通用、设备的顺序在 `make defconfig` 前执行 `patch -p1`。M28C 风扇曲线补丁位于 `patches/m28c/openwrt/`。
- `patches/common/bbrv3/` 保存通用 BBRv3 补丁。启用时，在 `make defconfig` 后按内核版本选择补丁：6.18 使用 `hack/` 中的 951 补丁并部署到 `target/linux/generic/hack-6.18/`，6.12 沿用 `bbr3/` 并部署到 `backport-6.12/`；同时禁用 `CONFIG_TCP_CONG_BBR1` 并部署 iproute2 诊断补丁。补丁来源、Commit 和 SHA256 见 `patches/common/bbrv3/UPSTREAM.md`。
- `patches/common/qosmate/` 是 QoSmate 的 `luci-app-qosmate` 翻译补丁；仅在 `enable_qosmate=true` 时，`scripts/prepare-packages.sh` 在克隆单包源码后按 `patch -p1` 应用，为上游已有的 `po/zh_Hans/qosmate.po` 增加 `luci-i18n-qosmate-zh-cn` 子包。说明见 `patches/common/qosmate/README.md`。
- `patches/photonicat2/wifi-init/openwrt/` 保存可选的光影猫二代 WiFi 初始化补丁。

## `profiles/`

- `profiles/common/target.config` 设置共用平台、固件格式、rootfs 大小、ccache 和 eBPF/BTF 等构建选项。
- `profiles/common/packages.txt` 设置共用软件包，包括 USB 串口、NCM/ECM 等 5G 拨号驱动；QoSmate 三件套不在此默认清单中，由 `enable_qosmate` 开关条件加入，其依赖由包的 `DEPENDS` 自动带入。5G 管理插件按设备区分：M28C 使用 QModem Next，光影猫二代使用 MT5700M。
- `profiles/<profile>/target.config` 选择单一上游设备，`profiles/<profile>/packages.txt` 可追加或覆盖共用软件包。

## `scripts/`

保存工作流调用的脚本。本地和 CI 的统一校验入口是 `scripts/run-checks.sh`。

- `common.sh`：公共函数，如日志、错误退出、路径检测。
- `run-checks.sh`：统一校验入口，依次执行 `bash -n`、ShellCheck、actionlint 和 `tests/test-*.sh`。
- `add-feeds.sh`：合并 `feeds/*.feeds`，并跳过重复 feed。
- `prepare-packages.sh`：按 `ENABLE_QOSMATE` 决定是否克隆 QoSmate 专用源码并应用 `patches/common/qosmate/*.patch`（关闭时跳过并清理旧构建残留），同时克隆 `package-sources.conf` 中的单包源码，复制 `local-packages/` 中的本地包并移除上游冲突包。
- `stage-kernel-patches.sh` 应用通用和所选设备的 ImmortalWrt 源码树补丁；通过清单实现幂等，切换 profile 或删除补丁时会自动撤销旧补丁。
- `patch-manifest.sh`：`stage-kernel-patches.sh` 和 `stage-bbrv3-patches.sh` 共享的补丁清单/撤销逻辑。
- `stage-bbrv3-patches.sh` 按内核版本放置 BBRv3 补丁，幂等清理旧补丁，并支持 `--disable`。
- `check-kernel-patches.sh` 在编译前解压目标内核源码并应用全部补丁，发现冲突立即终止。
- `update-bbrv3-patches.sh` 从指定 RK-action 提交提取 BBRv3 补丁、重写 `provenance.tsv` 并运行校验。
- `show-bbr-version.sh` 检测并对比补丁阶段与编译后的 `BBR_VERSION`。
- `validate-build.sh` 核对 `make defconfig` 后的设备、关键软件包（QoSmate 三件套是否选中取决于 `enable_qosmate`）、BBR 内核配置，以及上传前的镜像型号、SHA256 和按开关匹配的 QoSmate manifest。
- `stage-overlay.sh`：把 `files/` 注入 ImmortalWrt 的 rootfs overlay，并特殊处理 `files/usr/bin/`。
- `fetch-custom-config.sh`：拉取私人配置仓库，把其中的 overlay 文件补充到 ImmortalWrt 的 `files/`，本地同名文件优先。
- `prepare-overlay.sh`：依次执行本地 overlay、私人仓库合并、`/root` 脚本权限修正和构建期密钥注入。
- `inject-secrets.sh`：按 `configs/build-secrets.conf` 把环境变量中的真实密钥写入构建目录的 overlay 文件；支持 `BUILD_SECRETS_REQUIRED` 严格模式和 Actions 日志屏蔽。
- `overlay-bin-common.sh`：`stage-overlay.sh` 和 `fetch-custom-config.sh` 共享的 `/usr/bin` 二进制、脚本和压缩包识别逻辑。
- `generate-config.sh` 按通用配置、设备配置、`enable_qosmate` 条件包、`configs/custom.config` 的顺序合并，后面的配置可覆盖前面的同名项。
