# AIC8800 cfg80211 CIP 临时兼容补丁

本目录仅用于 ImmortalWrt 的 `package/kernel/aic8800`，覆盖该软件包实际编译的 USB、SDIO、PCIe 三套 Wi-Fi 驱动。

## 上游来源与当前状态

- ImmortalWrt 引入 CIP API 的提交：[bcfa594ab387](https://github.com/immortalwrt/immortalwrt/commit/bcfa594ab387ea4e28375164146c1127cb76586b)。mac80211 backports 的 `cfg80211_ops` 将 `add_key`、`get_key`、`del_key` 的 `bool pairwise` 参数改为 `enum nl80211_key_type`。
- Radxa 上游修复：[PR #122](https://github.com/radxa-pkg/aic8800/pull/122)、[e31c0316aca3](https://github.com/radxa-pkg/aic8800/commit/e31c0316aca3252345615cf6a52401e192448a90)。该提交将修复加入 Debian 补丁序列。ImmortalWrt 的 AIC8800 软件包自行应用自己的补丁序列。
- 2026-12-23 检查 ImmortalWrt master [78eb1c4aeb24](https://github.com/immortalwrt/immortalwrt/commit/78eb1c4aeb24ef3f48676a682255beb7fa31bc8b)，其 AIC8800 软件包仍使用 Radxa [89f865b80f5f](https://github.com/radxa-pkg/aic8800/commit/89f865b80f5f2ba6c0711c560e1d0191e87a1bf0)，应用官方补丁后的三套驱动仍使用旧接口。

`9999-local-cfg80211-cip.patch` 移植 Radxa 的密钥相关修复。只有在实际 backports 头文件已经使用 CIP 枚举，且全部驱动仍是旧接口时才放入软件包补丁目录。因此可以直接采用新版回调签名。现有固件接口仍接收布尔值，使用 `key_type == NL80211_KEYTYPE_PAIRWISE` 生成该值。连接时安装的 WEP 组密钥显式传入 `NL80211_KEYTYPE_GROUP`。

## 每次构建的检测流程

公共固件工作流在 `make defconfig` 后、全量编译之前执行：

```bash
python3 patches/common/aic8800/check-compat.py "$OPENWRT_DIR"
```

1. 从最终配置确认是否选择 AIC8800 Wi-Fi 驱动。
2. 使用当前 ImmortalWrt 软件包的 `prepare` 目标，在临时目录下载、解包和应用官方 mac80211 与 AIC8800 补丁，沿用其源码版本、哈希和补丁顺序。
3. 检查准备后 `cfg80211_ops` 中三项完整 C 函数签名，以及 USB、SDIO、PCIe 回调的完整签名、表项注册、固件密钥参数和 WEP 直接调用点。已有版本条件按照当前构建内核及 `BUILD_OPENWRT` 分支解析。是否需要 CIP 修复由实际 mac80211 接口决定。
4. 确认旧驱动存在且新版 API 生效时，先以零 fuzz 试应用仓库内固定补丁，再放入 `package/kernel/aic8800/patches/`。通过新的临时目录再次执行官方 `prepare` 并完整复查，保证正常构建会应用相同补丁。复查失败时退出并撤销此次放置。

Actions 日志会显示各总线检测结果和最终状态。

| 状态 | 处理方式 |
| --- | --- |
| `APPLIED` | 已验证旧驱动与 CIP API 不匹配，已应用并复查本地补丁 |
| `SKIPPED (upstream CIP adaptation verified ...)` | 官方驱动已适配 CIP API，跳过补丁 |
| `SKIPPED (legacy API and driver are compatible)` | 当前 mac80211 和驱动的旧接口兼容，跳过补丁 |
| `SKIPPED (no AIC8800 Wi-Fi driver selected)` | 当前配置未选入 AIC8800 Wi-Fi 驱动 |
| `FAILED` | 接口、使用语义、条件分支、软件包布局或补丁应用存在未知变化，终止构建 |

## 维护与移除

维护时先检查 [ImmortalWrt Issues](https://github.com/immortalwrt/immortalwrt/issues?q=aic8800)、[ImmortalWrt PR](https://github.com/immortalwrt/immortalwrt/pulls?q=aic8800)、[ImmortalWrt AIC8800 提交记录](https://github.com/immortalwrt/immortalwrt/commits/master/package/kernel/aic8800/)，以及 [Radxa Issues](https://github.com/radxa-pkg/aic8800/issues)、[Radxa PR](https://github.com/radxa-pkg/aic8800/pulls)、[Radxa Commits](https://github.com/radxa-pkg/aic8800/commits/main/)。

人工审查上游修改后才更新本地补丁及检查逻辑。检测过程通过 ImmortalWrt 自身的软件包规则取得源码，补丁来源为本目录中经过审查的固定文件。

当 ImmortalWrt 正式合入完整修复，核对日志中三套驱动均通过 `upstream CIP adaptation verified`，并完成一次固件编译验证后，可以移除：

- `patches/common/aic8800/` 整个目录。
- `tests/test-aic8800-compat.sh` 与 `tests/aic8800_compat_test.py`。
- `.github/workflows/build-immortalwrt.yml` 中的 AIC8800 专属预检步骤及本地构建文档中的对应命令。

复用已构建的 ImmortalWrt 工作目录时，也删除该次预检放入的 `package/kernel/aic8800/patches/9999-local-cfg80211-cip.patch`（如果存在），并清理其 `series` 条目。
