#!/usr/bin/env bash

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
# shellcheck source=scripts/common.sh
source "$PROJECT_DIR/scripts/common.sh"

need_file "$PROJECT_DIR/feeds/package-sources.conf"
need_file "$PROJECT_DIR/scripts/prepare-packages.sh"
command -v lua5.1 >/dev/null 2>&1 || die "需要 lua5.1 运行光影猫二代 rpcd 校验"
command -v jq >/dev/null 2>&1 || die "需要 jq 校验 rpcd 输出"

fixture="$(mktemp -d)"
trap 'rm -rf "$fixture"' EXIT

project="$fixture/project"
openwrt="$fixture/immortalwrt"
mkdir -p "$project/feeds" "$project/local-packages"
mkdir -p "$openwrt/package/utils/pcat-manager"
printf 'PKG_NAME:=pcat-manager\n' > "$openwrt/package/utils/pcat-manager/Makefile"

packages=(pcat-manager pcat2-display-mini luci-app-photonicat2)
for package in "${packages[@]}"; do
  mkdir -p "$openwrt/package/local/$package"
  awk -v package="$package" '$1 == package { print; count++ } END { exit count != 1 }' \
    "$PROJECT_DIR/feeds/package-sources.conf" >> "$project/feeds/package-sources.conf"
done

prepare_script="$PROJECT_DIR/scripts/prepare-packages.sh"
PROJECT_DIR="$project" SMARTDNS_PREBUILT_AUTO_UPDATE=0 \
  bash "$prepare_script" "$openwrt"

test ! -e "$openwrt/package/utils/pcat-manager"
for package in "${packages[@]}"; do
  test ! -e "$openwrt/package/local/$package"
  test -f "$openwrt/package/custom/$package/Makefile"
done

lua5.1 "$openwrt/package/custom/luci-app-photonicat2/root/usr/libexec/rpcd/photonicat2" list |
  jq -e 'has("display_settings") and has("display_preview")
      and has("power_status") and has("power_policy") and has("device_controls")' > /dev/null

test -f "$openwrt/package/custom/luci-app-photonicat2/htdocs/luci-static/resources/view/photonicat2-power.js"
test -f "$openwrt/package/custom/pcat-manager/patches/020-confirm-power-controls.patch"

log "光影猫二代套件源码接入校验通过"
