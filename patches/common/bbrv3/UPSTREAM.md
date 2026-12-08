# BBRv3 补丁来源与复现说明

本目录保存本项目使用的 BBRv3 补丁。6.18 与 6.12 使用不同的上游形态，请勿混用。

## 目录结构

```text
patches/common/bbrv3/
├── provenance.tsv                         # 机器可校验的来源清单（Commit / 路径 / SHA256）
├── iproute2/
│   └── 500-ss-output-TCP-BBRv3-diag-information.patch
├── kernel-6.12/
│   └── bbr3/                              # 6.12 沿用原有 19 个 backport 补丁
└── kernel-6.18/
    ├── hack/
    │   └── 951-net-tcp-bbr3-support.patch # 6.18 单一 hack 补丁
    └── openwrt/
        └── config-6.18-bbr1.patch         # 显式禁用 CONFIG_TCP_CONG_BBR1
```

部署规则由 `scripts/stage-bbrv3-patches.sh` 执行：

| 源目录 | 目标位置 | 适用内核 |
| --- | --- | --- |
| `kernel-<ver>/bbr3/` | `target/linux/generic/backport-<ver>/` | 6.12 |
| `kernel-<ver>/hack/` | `target/linux/generic/hack-<ver>/` | 6.18 |
| `kernel-<ver>/openwrt/` | 直接应用到 ImmortalWrt 源码树 | 6.18 |
| `iproute2/` | `package/network/utils/iproute2/patches/` | 全部 |

## 上游来源

- 仓库：<https://github.com/lunatickochiya/RK-action>
- 原始目录：`openwrt-2512-618-rk-dev/mypatch-core-618/mypatch-bbr-v3/`
- 首次迁移基线：`b01a4dab06b256ee828ac24dc9a5d2e96ca4eec6`
  （`bbr-v3: rebase 951 kernel patch for Linux 6.18.66`，2026-12-03）
- **当前锁定的提交、原始路径和每个文件的 SHA256 以
  [`provenance.tsv`](provenance.tsv) 为准**。该文件由更新脚本生成，不要手工修改。

`provenance.tsv` 同时记录外层 0010 / 0011 / 0016 补丁的 SHA256，便于确认本地提取
自哪一份上游文件。`tests/test-bbrv3-patches.sh` 会校验表中每个本地文件的 SHA256。

## 自动更新

```bash
scripts/update-bbrv3-patches.sh <40 位 RK-action commit>
```

脚本会：

1. 下载 0010、0011、0016 三个外层补丁；
2. 把 0010、0011 先应用到临时空目录，从其创建的文件中提取
   `951-net-tcp-bbr3-support.patch` 和
   `500-ss-output-TCP-BBRv3-diag-information.patch`（不依赖易变的行号）；
3. 校验 951 的 `rcv_collapse_credit` → `fast_ack_mode` 复位、`BBR_VERSION 3`、
   `TCP_CONG_BBR1` Kconfig/构建规则；
4. 校验 iproute2 补丁确实修改 `misc/ss.c` 且包含 BBRv3 字段；
5. 重写 `provenance.tsv`，默认运行 `tests/test-bbrv3-patches.sh`；
6. 校验失败时恢复更新前的补丁，避免留下半更新状态。

常用选项：

```text
--from-dir DIR   使用已下载的 0010/0011/0016，不访问网络
--openwrt DIR    更新后把补丁部署到该 ImmortalWrt 源码树并运行内核预检
--dry-run        只提取、校验并打印结果，不写入文件
--no-test        跳过更新后的测试（仅供离线测试使用）
```

每周的上游巡检工作流 `.github/workflows/upstream-compat.yml` 会克隆 ImmortalWrt
master，执行与本脚本相同的校验流程；巡检失败时按提示重新运行本脚本即可。

## 手工复现

```sh
commit=<40 位 commit>
base=https://raw.githubusercontent.com/lunatickochiya/RK-action/$commit/openwrt-2512-618-rk-dev/mypatch-core-618/mypatch-bbr-v3

curl -fL -o 0010.patch "$base/0010-kernel-update-TCP-BBR-to-v3.patch"
curl -fL -o 0011.patch "$base/0011-iproute2-ss-output-TCP-BBRv3-diag-information.patch"
curl -fL -o 0016.patch "$base/0016-kernel-config-disable-tcp-cong-bbr1.patch"

sha256sum 0010.patch 0011.patch 0016.patch
```

提取 0010 内嵌的 951 补丁（等价于更新脚本的做法）：

```sh
mkdir -p extract && cd extract
mkdir -p target/linux/generic/hack-6.18
patch -p1 < ../0010.patch
sha256sum target/linux/generic/hack-6.18/951-net-tcp-bbr3-support.patch
```

0011 中的 iproute2 补丁位于
`package/network/utils/iproute2/patches/500-ss-output-TCP-BBRv3-diag-information.patch`，
同样可以先应用 0011 再取出。0016 本身就是针对
`target/linux/generic/config-6.18` 的补丁，直接保存原文件即可。

## 6.18 为什么采用单一 hack 补丁

Linux 6.18.66 在 `tcp_disconnect()` 中新增了 `tp->rcv_collapse_credit = 0`，
旧版 20 个 backport 补丁中的 `0011` 因上下文变化无法应用，导致
`toolchain/kernel-headers` 的 `.prepared` 阶段失败。上游已将该系列 rebase 为
一个整体替换 `net/ipv4/tcp_bbr.c` 的 hack 补丁（`951-net-tcp-bbr3-support.patch`），
并在 `tcp_disconnect()` 中紧跟 `rcv_collapse_credit` 之后复位 `fast_ack_mode`。

6.12 仍使用原有的 `kernel-6.12/bbr3/` 补丁集，未做改动。

## BBR1 处理

`951` 补丁新增了 `CONFIG_TCP_CONG_BBR1`（算法名 `bbr1`）。BBRv3 本身仍以
`CONFIG_TCP_CONG_BBR` / 算法名 `bbr` 注册，因此 `kmod-tcp-bbr` 无需改动。
`kernel-6.18/openwrt/config-6.18-bbr1.patch` 在 `target/linux/generic/config-6.18`
中显式写入 `# CONFIG_TCP_CONG_BBR1 is not set`，避免非交互内核配置因新符号
`(NEW)` 提示而中止，同时不生成多余的 `tcp_bbr1.ko`。

## iproute2 诊断补丁

`0011` 中的 `500-ss-output-TCP-BBRv3-diag-information.patch` 来自 iproute2
上游提交 `ca7f11ebc4d4a99ccfd44be8555d505b26996c12`（Arjun Roy / Google），
用于让 `ss -i` 显示 BBRv3 的 `bbr_version`、`bw_hi`、`inflight_hi` 等信息。
更新脚本会把它与 iproute2 的其它补丁一起预检（需要 `dl/` 中有 iproute2 源码包，
或在巡检工作流中下载）。

RK-action 的 `0015-iproute2-build-quirk.patch` 未采用：它是与 BBRv3 无关的
`bridge/mdb.c` 头文件兼容补丁，iproute2 7.3.0 已包含 `#include <limits.h>`，
强行加入会重复且增加无关改动。

## 署名与许可

- BBRv3 内核实现来自 Google 的 BBR 项目及 `sdhz150/linux-bbr3` 的 6.18 回移，
  沿用上游 GPLv2/BSD 双许可与作者署名；补丁头部的 `From:` / `Signed-off-by:`
  原样保留。
- 951 外层补丁与 BBR1 配置补丁由 PonWrt Project / LunaticKochiya 维护。
- iproute2 诊断补丁作者为 Arjun Roy、Neal Cardwell、David Morley（Google），
  补丁头部的署名原样保留。
