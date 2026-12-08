# 本地复现构建

本文档给出与 GitHub Actions 等价的本地构建步骤，便于排查构建问题和验证补丁。
返回 [项目 README](../README.md) 或 [文档索引](README.md)。

本地环境建议使用 Linux（与 Actions 的 ubuntu-24.04 一致），并确保
Bash >= 4、GNU make、GNU sed、patch、rsync、libncurses-dev 等依赖齐全。
macOS 自带的 Bash 3.2 无法运行仓库中部分脚本（例如 ${var,,}）。

## 构建步骤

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
scripts/check-kernel-patches.sh "$OPENWRT_DIR" # 编译前内核补丁兼容性预检
make -C "$OPENWRT_DIR" -j"$(nproc)"
scripts/validate-build.sh bbr "$OPENWRT_DIR" "$profile"
scripts/validate-build.sh images "$OPENWRT_DIR" "$profile"
```
