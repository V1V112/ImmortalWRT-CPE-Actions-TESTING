#!/usr/bin/env bash

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
# shellcheck source=scripts/common.sh
source "$PROJECT_DIR/scripts/common.sh"

SOURCES="$PROJECT_DIR/feeds/package-sources.conf"
COMMON_PACKAGES="$PROJECT_DIR/profiles/common/packages.txt"
PATCH="$PROJECT_DIR/patches/common/qosmate/luci-app-qosmate-zh-cn.patch"
QOSMATE_REF=main
qosmate_packages=(qosmate luci-app-qosmate luci-i18n-qosmate-zh-cn)
qosmate_shared_deps=(firewall4 nftables-json kmod-sched kmod-sched-core kmod-ifb kmod-tun)

fail() {
  printf '失败：%s\n' "$*" >&2
  exit 1
}

assert_source() {
  local name="$1"
  local repo="$2"
  local ref="$3"
  local destination="$4"
  local source_path="$5"

  awk \
    -v name="$name" \
    -v repo="$repo" \
    -v ref="$ref" \
    -v destination="$destination" \
    -v source_path="$source_path" '
      $1 == name &&
      $2 == repo &&
      $3 == ref &&
      $4 == destination &&
      $5 == source_path &&
      NF == 5 {
        found = 1
      }
      END {
        exit !found
      }
    ' "$SOURCES" || fail "package-sources.conf 中的 $name 定义不匹配"
}

assert_source qosmate \
  https://github.com/hudra0/qosmate.git \
  "$QOSMATE_REF" \
  package/custom/qosmate \
  .
assert_source luci-app-qosmate \
  https://github.com/hudra0/luci-app-qosmate.git \
  "$QOSMATE_REF" \
  package/custom/luci-app-qosmate \
  .

# QoSmate 三件套不再属于默认软件包；默认携带的网络/流控依赖不能被误删。
for package in "${qosmate_packages[@]}"; do
  if grep -Fqx -- "$package" "$COMMON_PACKAGES"; then
    fail "profiles/common/packages.txt 不应默认列出 $package"
  fi
done
for package in "${qosmate_shared_deps[@]}"; do
  grep -Fqx -- "$package" "$COMMON_PACKAGES" ||
    fail "profiles/common/packages.txt 不应移除原有依赖 $package"
done

# 四种组合：两个 profile × enable_qosmate true/false。
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
for profile in m28c photonicat2; do
  for qosmate_enabled in false true; do
    openwrt="$tmp/$profile-$qosmate_enabled"
    mkdir -p "$openwrt"
    ENABLE_QOSMATE=$qosmate_enabled bash "$PROJECT_DIR/scripts/generate-config.sh" \
      "$openwrt" "$PROJECT_DIR/profiles/$profile" >/dev/null
    config="$openwrt/.config"

    for package in "${qosmate_packages[@]}"; do
      if [ "$qosmate_enabled" = true ]; then
        grep -Fxq "CONFIG_PACKAGE_${package}=y" "$config" ||
          fail "$profile ($qosmate_enabled) 生成的 .config 缺少 $package"
      else
        grep -Fxq "# CONFIG_PACKAGE_${package} is not set" "$config" ||
          fail "$profile ($qosmate_enabled) 生成的 .config 缺少 $package 的禁止选择项"
        if grep -Eq "^CONFIG_PACKAGE_${package}=(y|m)$" "$config"; then
          fail "$profile ($qosmate_enabled) 生成的 .config 不应选中 $package"
        fi
      fi
    done

    # 关闭 QoSmate 时，其他功能原有的网络与内核依赖必须继续选中。
    for package in "${qosmate_shared_deps[@]}"; do
      grep -Fxq "CONFIG_PACKAGE_${package}=y" "$config" ||
        fail "$profile ($qosmate_enabled) 的 .config 缺少原有依赖 $package"
    done

    # validate-build 的 config 模式还会核对设备专用包；补上上游 device profile 会选中的包。
    if [ "$profile" = photonicat2 ]; then
      printf 'CONFIG_PACKAGE_kmod-photonicat-pm=y\n' >> "$config"
    fi
    ENABLE_QOSMATE=$qosmate_enabled bash "$PROJECT_DIR/scripts/validate-build.sh" \
      config "$openwrt" "$profile"

    # 对应开关下，最终 manifest 不含或包含 QoSmate 软件包都必须能被校验。
    device="$(profile_device "$profile")"
    target_dir="$openwrt/bin/targets/rockchip/armv8"
    mkdir -p "$target_dir"
    name="immortalwrt-rockchip-armv8-${device}-squashfs-sysupgrade.img.gz"
    printf '示例镜像\n' > "$target_dir/$name"
    hash="$(sha256_of "$target_dir/$name")"
    jq -n --arg device "$device" --arg board "${device/_/,}" \
      --arg name "$name" --arg sha256 "$hash" '{
        target: "rockchip/armv8",
        profiles: {($device): {supported_devices: [$board], images: [{
          type: "sysupgrade", name: $name, sha256: $sha256
        }]}}
      }' > "$target_dir/profiles.json"

    manifest="$target_dir/test.manifest"
    : > "$manifest"
    if [ "$profile" = photonicat2 ]; then
      for package in pcat-manager pcat2-display-mini luci-app-photonicat2; do
        printf '%s - 1\n' "$package" >> "$manifest"
      done
    fi
    if [ "$qosmate_enabled" = true ]; then
      for package in "${qosmate_packages[@]}"; do
        printf '%s - 1\n' "$package" >> "$manifest"
      done
    fi
    ENABLE_QOSMATE=$qosmate_enabled bash "$PROJECT_DIR/scripts/validate-build.sh" \
      images "$openwrt" "$profile"

    cp "$manifest" "$manifest.original"
    if [ "$qosmate_enabled" = true ]; then
      grep -Fxv 'qosmate - 1' "$manifest.original" > "$manifest" || true
    else
      printf 'qosmate - 1\n' >> "$manifest"
    fi
    if ENABLE_QOSMATE=$qosmate_enabled bash "$PROJECT_DIR/scripts/validate-build.sh" \
      images "$openwrt" "$profile" >/dev/null 2>&1; then
      fail "$profile ($qosmate_enabled) 的 manifest 与开关状态不符时 validate-build 应失败"
    fi
    mv "$manifest.original" "$manifest"
  done
done

# 未指定 ENABLE_QOSMATE 时默认关闭。
openwrt="$tmp/default-disabled"
mkdir -p "$openwrt"
env -u ENABLE_QOSMATE bash "$PROJECT_DIR/scripts/generate-config.sh" \
  "$openwrt" "$PROJECT_DIR/profiles/m28c" >/dev/null
for package in "${qosmate_packages[@]}"; do
  grep -Fxq "# CONFIG_PACKAGE_${package} is not set" "$openwrt/.config" ||
    fail "未指定 ENABLE_QOSMATE 时不应生成 $package"
done

# 启用状态下缺任一 QoSmate 软件包，或禁用状态下选中 QoSmate，均应校验失败。
for profile in m28c photonicat2; do
  enabled_openwrt="$tmp/$profile-true"
  for package in "${qosmate_packages[@]}"; do
    cp "$enabled_openwrt/.config" "$enabled_openwrt/.config.original"
    grep -Fxv "CONFIG_PACKAGE_${package}=y" "$enabled_openwrt/.config.original" > "$enabled_openwrt/.config" || true
    if ENABLE_QOSMATE=true bash "$PROJECT_DIR/scripts/validate-build.sh" \
      config "$enabled_openwrt" "$profile" >/dev/null 2>&1; then
      fail "$profile 启用 QoSmate 但缺少 $package 时 validate-build 应失败"
    fi
    mv "$enabled_openwrt/.config.original" "$enabled_openwrt/.config"
  done

  disabled_openwrt="$tmp/$profile-false"
  cp "$disabled_openwrt/.config" "$disabled_openwrt/.config.original"
  printf 'CONFIG_PACKAGE_qosmate=y\n' >> "$disabled_openwrt/.config"
  if ENABLE_QOSMATE=false bash "$PROJECT_DIR/scripts/validate-build.sh" \
    config "$disabled_openwrt" "$profile" >/dev/null 2>&1; then
    fail "$profile 关闭 QoSmate 但选中 qosmate 时 validate-build 应失败"
  fi
  mv "$disabled_openwrt/.config.original" "$disabled_openwrt/.config"
done

# 补丁内容：只新增 zh-cn 翻译包，不动上游安装与默认配置逻辑。
test -f "$PATCH" || fail "缺少 $PATCH"
for needle in \
  'PKG_BUILD_DEPENDS:=luci-base/host' \
  'define Package/luci-i18n-qosmate-zh-cn' \
  '  DEFAULT:=LUCI_LANG_zh_Hans||(ALL&&m)' \
  "po2lmo ./po/zh_Hans/qosmate.po \$(1)/usr/lib/lua/luci/i18n/qosmate.zh-cn.lmo"; do
  grep -Fq -- "$needle" "$PATCH" || fail "翻译补丁缺少: $needle"
done

# 用上游 main 最新源码验证开启开关时的克隆、补丁应用和依赖声明。
fixture="$(mktemp -d)"
trap 'rm -rf "$tmp" "$fixture"' EXIT
project="$fixture/project"
openwrt="$fixture/immortalwrt"
mkdir -p "$project/feeds" "$project/local-packages" "$project/patches/common" "$openwrt"
cp -a "$PROJECT_DIR/patches/common/qosmate" "$project/patches/common/"
awk '$1 == "qosmate" || $1 == "luci-app-qosmate"' "$SOURCES" > "$project/feeds/package-sources.conf"

prepare_script="$PROJECT_DIR/scripts/prepare-packages.sh"
prepare_enabled_log="$fixture/prepare-enabled.log"
if ! PROJECT_DIR="$project" ENABLE_QOSMATE=true SMARTDNS_PREBUILT_AUTO_UPDATE=0 \
  bash "$prepare_script" "$openwrt" > "$prepare_enabled_log" 2>&1; then
  cat "$prepare_enabled_log" >&2
  fail "ENABLE_QOSMATE=true 的 prepare-packages 失败"
fi

qosmate_src="$openwrt/package/custom/qosmate"
luci_src="$openwrt/package/custom/luci-app-qosmate"
qosmate_makefile="$qosmate_src/Makefile"
luci_makefile="$luci_src/Makefile"

test -f "$qosmate_makefile" || fail "未克隆 qosmate 后端源码"
test -f "$luci_makefile" || fail "未克隆 luci-app-qosmate 源码"
grep -Fq 'define Package/luci-i18n-qosmate-zh-cn' "$luci_makefile" ||
  fail "翻译补丁未应用到 luci-app-qosmate/Makefile"
test -s "$luci_src/po/zh_Hans/qosmate.po" || fail "缺少上游 zh_Hans 翻译目录"

# HIDDEN 翻译包没有 Kconfig prompt；必须靠 DEFAULT 才能被 make defconfig 保留。
translation_block="$(sed -n '/^define Package\/luci-i18n-qosmate-zh-cn$/,/^endef$/p' "$luci_makefile")"
grep -Fq 'HIDDEN:=1' <<<"$translation_block" || fail "翻译包缺少 HIDDEN:=1"
grep -Fq 'DEFAULT:=LUCI_LANG_zh_Hans' <<<"$translation_block" ||
  fail "翻译包缺少语言默认值，make defconfig 会丢弃 CONFIG_PACKAGE_luci-i18n-qosmate-zh-cn=y"

# 上游 init 的 REQUIRED_PACKAGES 必须全部落在两个 Makefile 的 DEPENDS 中。
required_line="$(grep -m1 '^REQUIRED_PACKAGES=' "$qosmate_src/etc/init.d/qosmate")"
required="${required_line#*=}"
required="${required//\"/}"
dependencies="$(grep -h '^  DEPENDS:=' "$qosmate_makefile" "$luci_makefile" |
  sed 's/^  DEPENDS:=//; s/+/ /g')"
for package in $required; do
  grep -qw -- "$package" <<<"$dependencies" ||
    fail "上游 REQUIRED_PACKAGES 中的 $package 未出现在 DEPENDS 中"
done
for package in firewall4 kmod-sched kmod-sched-cake kmod-sched-ctinfo kmod-netem kmod-sched-red kmod-ifb kmod-veth; do
  grep -qw -- "$package" <<<"$dependencies" ||
    fail "QoSmate 的完整流量整形依赖缺少 $package"
done

# 确保上游的默认禁用逻辑仍存在（安装时把 global.enabled 从 1 改为 0）。
grep -Fq "s/option enabled '1'/option enabled '0'/" "$qosmate_makefile" ||
  fail "qosmate 安装规则不再默认禁用服务"

# 关闭开关后复用同一编译树：必须跳过克隆/补丁并清掉 QoSmate 的旧源码、构建输出和元数据缓存。
mkdir -p \
  "$openwrt/build_dir/target-test/qosmate" \
  "$openwrt/build_dir/target-test/keepme" \
  "$openwrt/staging_dir/target-test/stamp" \
  "$openwrt/bin/packages/test" \
  "$openwrt/tmp/info"
: > "$openwrt/staging_dir/target-test/stamp/.qosmate_installed"
: > "$openwrt/staging_dir/target-test/stamp/.other_installed"
: > "$openwrt/bin/packages/test/qosmate_1.0.ipk"
: > "$openwrt/bin/packages/test/luci-app-qosmate_1.0.ipk"
: > "$openwrt/bin/packages/test/other.ipk"
: > "$openwrt/tmp/info/.scan-packageinfo.stamp"
: > "$openwrt/tmp/.packageinfo"

prepare_disabled_log="$fixture/prepare-disabled.log"
if ! env -u ENABLE_QOSMATE PROJECT_DIR="$project" SMARTDNS_PREBUILT_AUTO_UPDATE=0 \
  bash "$prepare_script" "$openwrt" > "$prepare_disabled_log" 2>&1; then
  cat "$prepare_disabled_log" >&2
  fail "ENABLE_QOSMATE 未指定时的 prepare-packages 失败"
fi
grep -Fq '未启用 QoSmate，跳过软件包源码: qosmate' "$prepare_disabled_log" ||
  fail "关闭开关时未跳过 qosmate 源码"
if grep -Fq '正在克隆软件包源码: qosmate' "$prepare_disabled_log" ||
  grep -Fq '正在为第三方软件包应用补丁' "$prepare_disabled_log"; then
  fail "关闭开关时仍下载了 QoSmate 源码或应用了补丁"
fi
for stale in \
  "$openwrt/package/custom/qosmate" \
  "$openwrt/package/custom/luci-app-qosmate" \
  "$openwrt/build_dir/target-test/qosmate" \
  "$openwrt/staging_dir/target-test/stamp/.qosmate_installed" \
  "$openwrt/bin/packages/test/qosmate_1.0.ipk" \
  "$openwrt/bin/packages/test/luci-app-qosmate_1.0.ipk" \
  "$openwrt/tmp/info" \
  "$openwrt/tmp/.packageinfo"; do
  [ ! -e "$stale" ] || fail "关闭 QoSmate 后仍残留：$stale"
done
for kept in \
  "$openwrt/build_dir/target-test/keepme" \
  "$openwrt/staging_dir/target-test/stamp/.other_installed" \
  "$openwrt/bin/packages/test/other.ipk"; do
  [ -e "$kept" ] || fail "清理 QoSmate 残留时误删：$kept"
done

log "QoSmate 集成校验通过"
