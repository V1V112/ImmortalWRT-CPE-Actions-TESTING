# 本地 BBRv3 集成

本项目内置 BBRv3 内核补丁集，GitHub Actions 构建时会按当前内核版本自动选择补丁、
选择部署路径，并在正式编译前做一次完整的补丁兼容性预检。

## 默认行为

两个工作流都通过以下布尔输入默认启用 BBRv3：

```text
enable_bbrv3=true
```

启用后，`scripts/stage-bbrv3-patches.sh` 在 `make defconfig` 完成后读取 Rockchip
目标的内核版本（`KERNEL_PATCHVER`；若最终配置选中测试内核则读取
`KERNEL_TESTING_PATCHVER`），把匹配的补丁部署到对应位置。

## 目录与部署规则

```text
patches/common/bbrv3/
├── provenance.tsv                                    # Commit / 原始路径 / SHA256
├── iproute2/
│   └── 500-ss-output-TCP-BBRv3-diag-information.patch
├── kernel-6.12/
│   └── bbr3/                                         # 原有 19 个 backport 补丁
└── kernel-6.18/
    ├── hack/
    │   └── 951-net-tcp-bbr3-support.patch            # Linux 6.18.66 单一 hack 补丁
    └── openwrt/
        └── config-6.18-bbr1.patch                    # 禁用 CONFIG_TCP_CONG_BBR1
```

| 源目录 | 部署位置 | 应用方式 |
| --- | --- | --- |
| `kernel-<ver>/bbr3/` | `target/linux/generic/backport-<ver>/` | ImmortalWrt 内核准备阶段按文件名顺序应用 |
| `kernel-<ver>/hack/` | `target/linux/generic/hack-<ver>/` | 在 backport/pending 之后、平台补丁之前应用 |
| `kernel-<ver>/openwrt/` | ImmortalWrt 源码树 | 直接 `patch -p1`，并由清单记录以便撤销 |
| `iproute2/` | `package/network/utils/iproute2/patches/` | iproute2 打包时应用 |

如果 ImmortalWrt 切换到了本仓库尚未提供补丁的内核版本，脚本会提前失败，并打印
当前可用的本地内核版本。

## Linux 6.18：为什么改成单一 hack 补丁

ImmortalWrt master 升级到 Linux 6.18.66 后，`tcp_disconnect()` 增加了
`tp->rcv_collapse_credit = 0` 的复位。旧版 20 个 6.18 backport 补丁中的
`0011` 命中该上下文，导致 `toolchain/kernel-headers` 的 `.prepared` 阶段失败。

上游 `lunatickochiya/RK-action` 已把 6.18 系列 rebase 为一个整体替换
`net/ipv4/tcp_bbr.c` 的 hack 补丁 `951-net-tcp-bbr3-support.patch`，并在
`rcv_collapse_credit` 之后插入 `tp->fast_ack_mode = 0`。本项目直接使用该版本：

- 首次迁移基线提交：`b01a4dab06b256ee828ac24dc9a5d2e96ca4eec6`
- 路径：`openwrt-2512-618-rk-dev/mypatch-core-618/mypatch-bbr-v3/0010-kernel-update-TCP-BBR-to-v3.patch`

来源、复现命令和当前锁定的 Commit/SHA256 见
[`patches/common/bbrv3/UPSTREAM.md`](../patches/common/bbrv3/UPSTREAM.md) 与
[`patches/common/bbrv3/provenance.tsv`](../patches/common/bbrv3/provenance.tsv)。
`provenance.tsv` 是机器可校验的唯一来源清单，由更新脚本生成；
`tests/test-bbrv3-patches.sh` 会校验其中每个文件的 SHA256。

Linux 6.12 仍沿用原有的 `kernel-6.12/bbr3/*.patch`（部署到 `backport-6.12`），
补丁内容和行为未做改动。

## BBR1 与算法名称

951 补丁新增了 `CONFIG_TCP_CONG_BBR1`（算法名 `bbr1`）用于保留旧实现，但
BBRv3 仍以 `CONFIG_TCP_CONG_BBR`、算法名 `bbr`、模块 `tcp_bbr.ko` 注册：

- `kmod-tcp-bbr` 不需要改动，仍然打包 `tcp_bbr.ko`。
- `/etc/sysctl.d/99-bbrv3.conf` 中的 `net.ipv4.tcp_congestion_control=bbr` 保持不变。
- `kernel-6.18/openwrt/config-6.18-bbr1.patch` 在
  `target/linux/generic/config-6.18` 中写入 `# CONFIG_TCP_CONG_BBR1 is not set`，
  避免内核配置因新符号的 `(NEW)` 交互提示而中止，也不会生成多余的
  `tcp_bbr1.ko`。

## 上游巡检与补丁更新

ImmortalWrt master 的内核小版本会持续变化，951 补丁需要跟随上游 rebase。仓库提供两层机制：

1. **每周巡检**：`.github/workflows/upstream-compat.yml` 在每周一 02:00（Asia/Shanghai）
   克隆 ImmortalWrt master，放置 BBRv3 补丁并运行完整的
   `scripts/check-kernel-patches.sh`。失败时 Actions 会通知仓库维护者，并在
   步骤摘要中提示处理方式，避免等到正式构建才发现补丁冲突。
2. **一键更新**：

   ```bash
   scripts/update-bbrv3-patches.sh <40 位 RK-action commit>
   ```

   脚本从 0010/0011/0016 外层补丁中提取新文件，校验关键内容后重写
   `provenance.tsv` 并运行 `tests/test-bbrv3-patches.sh`；校验失败会恢复旧文件。
   加 `--openwrt "$OPENWRT_DIR"` 可在更新后立即执行部署和内核预检。

也可以用 `--from-dir DIR` 使用预先下载的三个外层补丁离线更新。详细参数见
[`patches/common/bbrv3/UPSTREAM.md`](../patches/common/bbrv3/UPSTREAM.md)。

## iproute2 诊断补丁

`patches/common/bbrv3/iproute2/500-ss-output-TCP-BBRv3-diag-information.patch`
来自 RK-action 的 0011 补丁，可让 `ss -i` 输出 BBRv3 的 `version`、`bw_hi`、
`inflight_hi`、`mode`、`phase` 等诊断字段，同时兼容 BBRv1。该补丁已针对
ImmortalWrt master 使用的 iproute2 7.3.0 做过 `--fuzz=0` 验证。

RK-action 的 `0015-iproute2-build-quirk.patch` 未采用：它只修 `bridge/mdb.c`
的头文件包含，与 BBRv3 无关，且 iproute2 7.3.0 已包含 `<limits.h>`。

## 幂等性与禁用清理

`scripts/stage-bbrv3-patches.sh` 会在每次部署前读取
`<openwrt>/.bbrv3-manifest`，先移除上次放置的补丁、撤销应用到源码树的补丁，
再按当前内核版本重新部署。因此：

- 同一命令重复执行不会重复放置补丁。
- 从 6.18 切换到 6.12 不会残留 951 hack 补丁或 config-6.18 改动。
- 旧版 6.18 补丁（`backport-6.18/010-bbr3-*.patch`）会被自动清理。

将 `enable_bbrv3` 设为 `false`（或执行 `scripts/stage-bbrv3-patches.sh --disable`）时：

1. 不会放置任何 BBRv3 内核补丁、config-6.18 补丁或 iproute2 诊断补丁。
2. 上一次部署的补丁会被清理，使用 ImmortalWrt 原生 `tcp_bbr.c`（BBR v1）。
3. `kmod-tcp-bbr`、`kmod-sched` 和 `files/etc/sysctl.d/99-bbrv3.conf` 保持不变，
   运行时仍选择 `fq` + `bbr`，实际生效的是内核自带的 BBR 实现。

## 内核补丁兼容性预检

`scripts/check-kernel-patches.sh` 在 `make download` 之后、`make` 之前运行：

1. 从 `target/linux/generic/kernel-<ver>` 读取 `LINUX_VERSION` 与
   `LINUX_KERNEL_HASH`。
2. 使用 `dl/` 中已下载的内核源码包（缺失时自动从 kernel.org 下载），校验 SHA256。
3. 解压到临时目录，叠加 `target/linux/generic/files` 和
   `target/linux/rockchip/files`，与 ImmortalWrt `Kernel/Patch` 的行为一致。
4. 按 backport → pending → hack → platform 的顺序应用全部补丁。
5. 启用 BBRv3 时校验 `BBR_VERSION=3`、算法名为 `bbr`、`tcp_bbr1.c` 已生成、
   `CONFIG_TCP_CONG_BBR1` 已显式禁用。
6. 如果 `dl/` 中已有 iproute2 源码包，再对 iproute2 的全部补丁（含 BBRv3 诊断补丁）
   做一次 `patch -p1` 预检；源码包缺失时默认告警跳过，设置
   `KERNEL_PRECHECK_DOWNLOAD_IPROUTE2=1` 时从 kernel.org 下载后再校验
   （巡检工作流使用该模式）。

任一处冲突都会立即终止，并打印补丁路径、`patch` 输出和 `.rej` 内容。
本地可这样复现：

```bash
KERNEL_PRECHECK_TARBALL=/path/to/linux-6.18.66.tar.xz \
  scripts/check-kernel-patches.sh "$OPENWRT_DIR"
KERNEL_PRECHECK_KEEP=1 ...  # 保留临时内核树，便于排查
```

## fq qdisc 支持

BBR 推荐使用 Linux `fq`，不是 `fq_codel` 或 `fq_pie`。在 ImmortalWrt
`master` 的内核模块定义中，`sch_fq` 由 `kmod-sched` 提供。如果
`tc qdisc ... fq` 报错 `Specified qdisc not found`，请检查最终构建配置是否包含：

```text
CONFIG_PACKAGE_kmod-sched=y
CONFIG_PACKAGE_kmod-tcp-bbr=y
CONFIG_PACKAGE_tc-full=y
```

运行时检查：

```sh
lsmod | grep sch_fq
sysctl net.ipv4.tcp_congestion_control net.core.default_qdisc
tc qdisc replace dev eth0 root fq
tc -s qdisc show dev eth0
ss -ti dst 1.1.1.1
```

## BBR 版本检测

工作流会检测并对比三次 BBR 版本：

1. 补丁部署完成后：从已放置的补丁读取（`BBR_VERSION_SOURCE_MODE=patch`）。
2. 固件编译完成后：从目标内核的 `net/ipv4/tcp_bbr.c` 读取
   （`BBR_VERSION_SOURCE_MODE=source`，优先使用 `build_dir/target-*/linux-rockchip_*`）。
3. 编译完成后：`scripts/validate-build.sh bbr` 核对内核 `.config`、`tcp_bbr.ko`
   和 `BBR_VERSION=3`。

启用 BBRv3 时，前后两次检测都要求 `BBR_VERSION=3`；若读取不到或版本不符，
工作流会直接失败，而不是仅打印提示。两次检测都会把版本和来源写入步骤摘要。

禁用 BBRv3 时，工作流记录并比较 `BBR_VERSION=1`（上游默认实现没有
`BBR_VERSION` 宏），并校验内核源码中不包含 `BBR_VERSION`。

## 缓存

工作流的 ccache key 包含 `hashFiles('patches/**')`，BBRv3 补丁更新会自动切换
ccache 键；`dl/` 缓存与内核版本无关，但预检会校验源码包 SHA256。因此升级补丁
不会复用与旧内核源码不匹配的编译缓存。

## 维护开关

必要时可在工作流中覆盖以下环境变量：

```bash
BBRV3_PATCH_ROOT=/path/to/patches/common/bbrv3
BBRV3_ENABLED=false                    # 等价于 --disable
KERNEL_PRECHECK_TARBALL=/path/to/linux-6.18.66.tar.xz
KERNEL_PRECHECK_CACHE=/path/to/dl
KERNEL_PRECHECK_KEEP=1
KERNEL_PRECHECK_DOWNLOAD_IPROUTE2=1   # 允许预检自行下载 iproute2 源码包
```
