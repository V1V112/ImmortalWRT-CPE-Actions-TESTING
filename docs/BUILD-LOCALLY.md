# 本地复现构建

本文档给出与 GitHub Actions 等价的本地构建步骤，便于排查构建问题和验证补丁。
返回 [项目 README](../README.md) 或 [文档索引](README.md)。

本地环境建议使用 Linux（与 Actions 的 ubuntu-24.04 一致），并确保
Bash >= 4、GNU make、GNU sed、patch、rsync、libncurses-dev 等依赖齐全。
macOS 自带的 Bash 3.2 无法运行仓库中部分脚本（例如 ${var,,}）。

## 运行统一校验

在 Linux（或 Bash >= 4 + GNU 工具）环境执行：

```bash
scripts/run-checks.sh
```

脚本会依次运行 `bash -n`、ShellCheck、actionlint 和全部 `tests/test-*.sh`。
本机缺少某个测试的依赖时，可以按文件名跳过：

```bash
RUN_CHECKS_SKIP="test-photonicat2-packages.sh" scripts/run-checks.sh
```

需要强制要求 ShellCheck/actionlint 存在时，设置 `REQUIRE_SHELLCHECK=1`、
`REQUIRE_ACTIONLINT=1`（CI 使用）。

## 构建步骤

GitHub Actions 中的主要构建步骤等价于：

```bash
profile=photonicat2 # 也可选 m28c
export PROJECT_DIR="$PWD"
export OPENWRT_DIR="$PROJECT_DIR/workdir/immortalwrt-$profile"
git clone --depth=1 --single-branch --branch master https://github.com/immortalwrt/immortalwrt.git "$OPENWRT_DIR"
git -C "$OPENWRT_DIR" rev-parse HEAD

# 默认不编入 QoSmate；需要时取消注释（同时影响源码准备、配置生成和校验）
# export ENABLE_QOSMATE=true

scripts/add-feeds.sh "$OPENWRT_DIR"
cd "$OPENWRT_DIR"
./scripts/feeds update -a
./scripts/feeds install -a
cd "$PROJECT_DIR"

scripts/prepare-packages.sh "$OPENWRT_DIR"
scripts/apply-compile-optimizations.sh "$OPENWRT_DIR"
ENABLE_WIFI_INIT_FIX=true scripts/stage-kernel-patches.sh "$OPENWRT_DIR" "$profile"

# 可选：构建期注入 Cloudflare DDNS Token（详见 PRIVATE-REPO-INTEGRATION.md）
export DDNS_CF_API_TOKEN='<Cloudflare API Token>'
export BUILD_SECRETS_REQUIRED=true

scripts/prepare-overlay.sh "$OPENWRT_DIR"
scripts/generate-config.sh "$OPENWRT_DIR" "profiles/$profile"
make -C "$OPENWRT_DIR" defconfig
scripts/validate-build.sh config "$OPENWRT_DIR" "$profile"
python3 patches/common/aic8800/check-compat.py "$OPENWRT_DIR" # AIC8800 专属兼容性预检
scripts/stage-bbrv3-patches.sh "$OPENWRT_DIR" # 对应工作流的 enable_bbrv3=true

make -C "$OPENWRT_DIR" download -j"$(nproc)"
scripts/check-kernel-patches.sh "$OPENWRT_DIR" # 编译前内核补丁兼容性预检
make -C "$OPENWRT_DIR" -j"$(nproc)"
scripts/validate-build.sh bbr "$OPENWRT_DIR" "$profile"
scripts/validate-build.sh images "$OPENWRT_DIR" "$profile"
```
