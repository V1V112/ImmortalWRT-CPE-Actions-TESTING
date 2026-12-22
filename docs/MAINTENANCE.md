# 维护说明

## 目录职责

`.github/workflows/build-immortalwrt.yml` 只负责 CI 流程。能放到配置文件和脚本里的东西都不要直接写死在工作流里。

`profiles/common/` 保存共用平台设置和默认软件包，包括两款设备共用的 5G 拨号驱动；5G 管理插件按设备放在各自的 `packages.txt` 中，M28C 用 QModem Next，光影猫二代用 MT5700M。

`profiles/m28c/` 和 `profiles/photonicat2/` 各自选中 `rockchip/armv8` 下的一个上游设备，并可覆盖通用软件包。自定义原始 Kconfig 统一写入 `configs/custom.config`。QoSmate 由工作流 `enable_qosmate` 开关控制，默认关闭。

`patches/common/` 保存通用补丁，`patches/m28c/` 和 `patches/photonicat2/` 保存对应设备的补丁。`openwrt/*.patch` 在生成配置前直接应用到 ImmortalWrt 源码树。BBRv3 根据最终配置选择内核版本：6.18 使用 `kernel-6.18/hack/` 的 951 补丁并放入 `hack-6.18`，6.12 使用 `kernel-6.12/bbr3/` 并放入 `backport-6.12`。补丁来源记录在 `patches/common/bbrv3/provenance.tsv`。

`docs/README.md` 是文档索引。`docs/archive/` 保存 v1.1.0 及更早的历史文档，不再随仓库更新，排查问题时优先看现行文档。

`feeds/third-party.feeds` 放默认第三方 feeds，`feeds/custom.feeds` 放你后续自己追加的 feeds。

`feeds/package-sources.conf` 放不适合作为 feed 添加、需要直接克隆到 `package/custom` 的源码包，比如第三方 MosDNS、momo、QoSmate。QoSmate 的两个条目跟踪 `main` 最新源码，只在 `enable_qosmate=true` 时由 `prepare-packages.sh` 处理；其 LuCI 翻译由 `patches/common/qosmate/` 的补丁提供。上游变化导致补丁或依赖检查失败时请按 [QOSMATE.md](QOSMATE.md) 重新确认。

`local-packages/` 放你自己维护的本地 OpenWrt 包源码。

`files/` 是固件 rootfs overlay。`files/etc` 对应 `/etc`，`files/usr/bin` 对应 `/usr/bin`。

## 常见修改

两个固件编译入口和上游巡检工作流都固定拉取 ImmortalWrt `master`。`profile` 选择设备，默认为 `photonicat2`。实际提交写入构建日志、Actions 摘要和产物中的 `immortalwrt.commit`。

固定某个第三方包版本：把 `feeds/package-sources.conf` 或 `feeds/third-party.feeds` 里的分支名改成 tag 或 commit 可取到的 ref。

添加源码包：如果是 feed，写到 `feeds/custom.feeds`；如果是单包仓库，写到 `feeds/package-sources.conf`；如果是本地包，放到 `local-packages/`。

追加二进制工具：直接放可执行文件、目录或压缩包到 `files/usr/bin/`。目录和压缩包会优先选择 Linux aarch64/arm64 ELF，其次选择脚本。

使用私人配置仓库：运行工作流时填写 `custom_config_repo` 和 `custom_config_branch`。如果缺少私人配置就不应继续构建，把 `custom_config_required` 设为 `true`。

构建期密钥：私人配置仓库只保留占位符，真实值放本仓库 Actions Secret；占位符映射维护在 `configs/build-secrets.conf`，由 `scripts/inject-secrets.sh` 在 overlay 合并后注入。工作流参数 `require_build_secrets` 默认 `true`，占位符存在但 Secret 缺失时会终止构建。

## 上游变化与补丁预检

- `upstream-compat.yml` 每周一自动克隆 ImmortalWrt master，检查内核/iproute2 补丁和两台设备的源码树补丁（M28C 风扇 DTS、光影猫二代 WiFi 初始化）是否仍可应用；也可在 Actions 页面手动触发。
- 更新 BBRv3 补丁：`scripts/update-bbrv3-patches.sh <40 位 RK-action commit>`。脚本会更新 `patches/common/bbrv3/provenance.tsv` 并运行校验；加 `--openwrt "$OPENWRT_DIR"` 可顺便部署并预检。
- 更新 QoSmate：两个源码条目跟踪 `main`，并由 `enable_qosmate`（默认 `false`）控制是否编入；上游有改动时确认 `qosmate` 的 `DEPENDS` / `REQUIRED_PACKAGES` 与 `patches/common/qosmate/luci-app-qosmate-zh-cn.patch` 仍然有效；QoSmate 的兼容性检查结论见 [QOSMATE.md](QOSMATE.md)。
- 设备源码树补丁失效时，按新的 master 文件重新生成补丁，只保留必要改动。光影猫二代 WiFi 补丁的导入语句片段刻意只保留少量上下文，避免上游新增 `wifi.*` import 时整块失效；改动后用 `patch --dry-run` 和 `git apply --check` 验证。
- 预检通过但内核版本已变化时，仍建议触发一次完整固件构建，确认 kernel-headers 和实际镜像正常。

## 可复现构建

默认配置跟踪上游最新版本：ImmortalWrt 固定拉取 `master`，`feeds/package-sources.conf` 中的单包源码多数跟 `main`/`master`。这适合持续集成，但不同时间的构建内容会变化。需要复现某次构建时：

- 用产物中的 `immortalwrt.commit` 固定 ImmortalWrt 提交，或在自己的分支上改为对应 tag/commit；
- 把 `feeds/third-party.feeds`、`feeds/custom.feeds` 和 `feeds/package-sources.conf` 中的 ref 改为该次构建使用的 tag 或 40 位 commit；
- 记录本仓库 commit 和 `patches/common/bbrv3/provenance.tsv`，确保内核补丁一致。

## 本地与 CI 校验

修改脚本、测试或工作流后，运行 `scripts/run-checks.sh`。它会执行 `bash -n`、
ShellCheck、actionlint 和全部 `tests/test-*.sh`，与 `validate.yml` 使用同一入口。
缺少依赖时可用 `RUN_CHECKS_SKIP` 跳过指定测试。

## 编译失败排查顺序

1. 看“生成 .config 配置”步骤，确认关键包是否被选中。
2. 如果提示 `unknown package`，检查包名是否真的存在，或第三方 feed 是否拉取成功。
3. 如果 MosDNS 和上游自带包冲突，检查 `prepare-packages.sh` 是否已删除 `package/feeds/packages/mosdns`。
4. 如果 Go 包编译失败，优先确认 ImmortalWrt 当前分支的 `feeds/packages/lang/golang` 版本是否满足第三方包要求。
5. 如果 `/usr/bin` 压缩包识别错了，改成直接放目标二进制文件，或者把压缩包内不需要的其它平台文件删掉。
6. 如果提示“无法应用补丁（OpenWrt 源码树）”，说明上游改了对应文件；按“上游变化与补丁预检”重新生成补丁，不要直接跳过补丁。

## 上游与实机验收

核对提交 `73bc086a62f951d96e5d7404f04c4d73e141cad2` 时，Rockchip 使用 Linux 6.18.60。内核的 `drivers/usb/serial/option.c` 包含 `USB_DEVICE_INTERFACE_CLASS(0x3466, 0x3301, 0xff)`，上游注释为 `TDTECH MT5710-CN`。旧本地补丁按整个设备匹配，已移除。 [ImmortalWrt 内核版本](https://github.com/immortalwrt/immortalwrt/blob/73bc086a62f951d96e5d7404f04c4d73e141cad2/target/linux/generic/kernel-6.18) [Linux option 驱动](https://github.com/gregkh/linux/blob/v6.18.60/drivers/usb/serial/option.c#L2514)

- 分别运行两个 profile，确认 `make defconfig` 后的目标、驱动和 5G 管理插件校验通过（M28C 为 QModem Next，光影猫二代为 MT5700M）。在产物中核对 `immortalwrt.commit`、`profiles.json` 及设备对应的 sysupgrade 镜像。
- 两台设备分别冷启动，确认 MT5700 上电并枚举为 `3466:3301`。记录可用的 `/dev/ttyUSB*`，对实机 AT 串口发出 `AT` 并确认收到 `OK`。验证使用 NCM 或 ECM 拨号后能获得地址并联网。
- 光影猫二代在正常负载升温、卸载后降温的过程中，记录 `pcat-pm-fan` 的 `cur_state` 与 `pcat_pm_hwmon_speed_fan` 的 `fan1_input`，确认风扇自动升档和降档，并记录各档的实际 RPM。 [ImmortalWrt 光影猫电源管理驱动](https://github.com/immortalwrt/immortalwrt/blob/73bc086a62f951d96e5d7404f04c4d73e141cad2/package/kernel/photonicat-pm/src/photonicat-pm.c)
