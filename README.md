# ImmortalWrt M28C 与光影猫二代 GitHub Actions 固件构建器

两个固件编译入口使用同一套流程，每次为所选设备生成可下载的 ImmortalWrt 固件。构建合并共用配置、设备配置、第三方 feeds、本地软件包、补丁和 rootfs overlay。

仓库另有一个每周运行的上游兼容性巡检工作流，用于提前发现 ImmortalWrt 内核或 iproute2 变化导致的 BBRv3 补丁冲突，避免等到正式构建才发现问题。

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

## 主要特性

- 单设备镜像：SquashFS + gzip，rootfs 默认 `1024 MB`，启用 ccache。
- LuCI 中文界面、Argon/Carbon 主题、ttyd 网页终端。
- Firewall4/nftables、flow offload、TProxy，内置 `ip-full`、`tc-full`。
- 内置 BBRv3 补丁与 `fq` qdisc 支持；可通过 `enable_bbrv3` 关闭并回退原生 BBR v1。
- QoSmate 流量整形（CAKE / HFSC / HTB / Hybrid），含 LuCI 管理界面与简体中文翻译；默认禁用，需在 LuCI 中手动启用。
- 5G 模块驱动与 QMI/MBIM/NCM/ECM 拨号；M28C 使用 QModem，光影猫二代使用 MT5700M 管理插件。
- SmartDNS、MosDNS、momo、v2ray geodata。
- 构建期密钥注入：私人配置仓库只保存 Cloudflare DDNS 等占位符，真实 Token 由 Actions Secret 在编译时写入固件。
- M28C PWM 风扇曲线；光影猫二代电源管理、副屏与 MT7922 Wi-Fi。
- eBPF/BTF、bpftool。

完整清单见 [docs/FEATURES.md](docs/FEATURES.md)。

## 快速使用

1. 将本仓库推送到自己的 GitHub 仓库。
2. 打开 `Settings → Secrets and variables → Actions`，按需添加 Secret：

   | Secret | 用途 | 何时需要 |
   | --- | --- | --- |
   | `CUSTOM_CONFIG_TOKEN` | 拉取私人 OpenWrt 配置仓库。GitHub 在 <https://github.com/settings/tokens> 生成 classic token 并勾选 `repo` scope；Gitee/自建 Git 用对应访问令牌 | 使用 `custom_config_repo` 时 |
   | `DDNS_CF_API_TOKEN` | 编译时替换 `etc/config/ddns` 中的 Cloudflare Token 占位符 | 私人配置中保留了 DDNS Token 占位符时 |

   如果私人配置中使用了 DDNS 占位符，配置仓库里继续保留它，不要把真实密钥提交进去：

   ```text
   option password '填写 CloudFlare API Token令牌'
   ```

   `DDNS_CF_API_TOKEN` 建议在 Cloudflare 用 **Edit zone DNS** 模板创建，只授权需要的域名，不要使用 Global API Key。占位符存在但未配置该 Secret 时，`require_build_secrets=true`（默认）会终止构建。完整步骤见 [docs/PRIVATE-REPO-INTEGRATION.md](docs/PRIVATE-REPO-INTEGRATION.md)。
3. 打开仓库页面的 `Actions`。
4. 选择「编译 ImmortalWrt 固件」或「编译 ImmortalWrt 固件（支持私人配置仓库）」，并点击 `Run workflow`（运行工作流）。
5. 在 `profile` 中选择设备。默认是 `photonicat2`，也可选择 `m28c`；使用私人配置时同时填写 `custom_config_repo` 和 `custom_config_branch`。
6. 等待编译完成后，在本次工作流的 `Artifacts`（构建产物）中下载固件。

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
| `require_build_secrets` | 构建期密钥（如 `DDNS_CF_API_TOKEN`）缺失时是否终止构建，默认 `true` |
| `extra_feeds` | 临时追加 OpenWrt feed，每行一个 `src-git` 配置 |
| `extra_packages` | 临时追加或禁用软件包，包名前加 `-` 表示禁用 |
| `extra_config` | 临时追加原始 Kconfig 配置行 |
| `upload_packages` | 是否额外上传 `bin/packages` |
| `verbose_fallback` | 编译失败后是否用 `make -j1 V=s` 重新输出详细日志 |
| `enable_wifi_init_fix` | 修复光影猫二代 WiFi 初始化，默认启用。优先在 MT7922 创建单个 5 GHz 热点，缺卡时回退到 AIC8800，默认国家代码为 `CN` |
| `enable_bbrv3` | 是否启用本仓库内置 BBRv3 补丁；禁用时使用 ImmortalWrt 默认 BBR v1 |

`upstream-compat.yml` 是定时巡检工作流，不需要手动填写参数，也可以在 Actions 页面手动触发。

## 仓库结构

```text
.
|-- .github/workflows/             # GitHub Actions 编译流程
|   |-- build-immortalwrt.yml
|   |-- build-immortalwrt-with-private-config.yml
|   `-- upstream-compat.yml
|-- configs/                       # Kconfig 与构建期密钥映射
|   |-- build-secrets.conf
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

各目录、工作流与脚本的详细说明见 [docs/REPOSITORY.md](docs/REPOSITORY.md)。

## 文档

- [docs/README.md](docs/README.md)：文档索引
- [docs/FEATURES.md](docs/FEATURES.md)：固件特性与硬件说明
- [docs/REPOSITORY.md](docs/REPOSITORY.md)：目录、工作流与脚本说明
- [docs/BBRV3.md](docs/BBRV3.md)：BBRv3 集成、预检、上游巡检与补丁更新
- [docs/QOSMATE.md](docs/QOSMATE.md)：QoSmate 集成、依赖与兼容性检查
- [docs/BUILD-LOCALLY.md](docs/BUILD-LOCALLY.md)：本地复现构建
- [docs/CUSTOMIZE.md](docs/CUSTOMIZE.md)：软件包、feed 与源码定制
- [docs/PRIVATE-REPO-INTEGRATION.md](docs/PRIVATE-REPO-INTEGRATION.md)：私人配置仓库快速开始、完整指南与故障排查
- [docs/MAINTENANCE.md](docs/MAINTENANCE.md)：维护说明
- [docs/archive/](docs/archive/)：历史文档（v1.1.0 及更早，不再更新）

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
- 构建期密钥注入：占位符映射在 `configs/build-secrets.conf`，真实值放仓库 Actions Secret，详见 [docs/PRIVATE-REPO-INTEGRATION.md](docs/PRIVATE-REPO-INTEGRATION.md) 的“构建期注入密钥”一节。
- BBRv3 补丁更新：`scripts/update-bbrv3-patches.sh <commit>`，详见 [docs/BBRV3.md](docs/BBRV3.md)。
- 上游兼容性巡检：`.github/workflows/upstream-compat.yml`，每周自动运行一次，也可手动触发。
- 本地/CI 统一校验：`scripts/run-checks.sh`。

## 参考项目

- ImmortalWrt: https://github.com/immortalwrt/immortalwrt
- Momo: https://github.com/nikkinikki-org/OpenWrt-momo
- MosDNS: https://github.com/sbwml/luci-app-mosdns
- QModem: https://github.com/FUjr/QModem
- MT5700M Manager: https://github.com/V1V112/luci-app-mt5700m
- Fan Control: https://github.com/rockjake/luci-app-fancontrol
