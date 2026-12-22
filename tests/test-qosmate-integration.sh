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

# 两款设备共用：后端、LuCI 界面和由补丁生成的简体中文翻译包。
for package in qosmate luci-app-qosmate luci-i18n-qosmate-zh-cn; do
  [ "$(grep -Fxc -- "$package" "$COMMON_PACKAGES")" -eq 1 ] ||
    fail "profiles/common/packages.txt 应且仅应包含一次 $package"
done

# 上游 qosmate 的 DEPENDS 已包含这些模块，不在 packages.txt 里重复列出。
for package in kmod-sched-cake kmod-sched-ctinfo kmod-netem kmod-sched-red kmod-veth coreutils-sleep; do
  if grep -Fqx -- "$package" "$COMMON_PACKAGES"; then
    fail "profiles/common/packages.txt 不应重复列出 qosmate 的依赖 $package"
  fi
done

# 生成配置中必须包含三个入口包，缺少任一包时 validate-build 应报错。
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
for profile in m28c photonicat2; do
  openwrt="$tmp/$profile"
  mkdir -p "$openwrt"
  bash "$PROJECT_DIR/scripts/generate-config.sh" "$openwrt" "$PROJECT_DIR/profiles/$profile"
  for package in qosmate luci-app-qosmate luci-i18n-qosmate-zh-cn; do
    grep -Fxq "CONFIG_PACKAGE_${package}=y" "$openwrt/.config" ||
      fail "$profile 生成的 .config 缺少 $package"
  done

  # validate-build 的 config 模式还会核对设备专用包；补上上游 device profile 会选中的包。
  if [ "$profile" = photonicat2 ]; then
    printf 'CONFIG_PACKAGE_kmod-photonicat-pm=y\n' >> "$openwrt/.config"
  fi
  bash "$PROJECT_DIR/scripts/validate-build.sh" config "$openwrt" "$profile"

  for package in qosmate luci-app-qosmate luci-i18n-qosmate-zh-cn; do
    cp "$openwrt/.config" "$openwrt/.config.original"
    sed "/^CONFIG_PACKAGE_${package}=y$/d" "$openwrt/.config.original" > "$openwrt/.config"
    if bash "$PROJECT_DIR/scripts/validate-build.sh" config "$openwrt" "$profile" >/dev/null 2>&1; then
      fail "$profile 缺少 $package 时 validate-build 应失败"
    fi
    mv "$openwrt/.config.original" "$openwrt/.config"
  done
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

# 用上游 main 最新源码验证克隆、补丁应用和依赖声明。
fixture="$(mktemp -d)"
trap 'rm -rf "$tmp" "$fixture"' EXIT
project="$fixture/project"
openwrt="$fixture/immortalwrt"
mkdir -p "$project/feeds" "$project/local-packages" "$project/patches/common" "$openwrt"
cp -a "$PROJECT_DIR/patches/common/qosmate" "$project/patches/common/"
awk '$1 == "qosmate" || $1 == "luci-app-qosmate"' "$SOURCES" > "$project/feeds/package-sources.conf"

prepare_script="$PROJECT_DIR/scripts/prepare-packages.sh"
PROJECT_DIR="$project" SMARTDNS_PREBUILT_AUTO_UPDATE=0 \
  bash "$prepare_script" "$openwrt" >/dev/null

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

log "QoSmate 集成校验通过"
