#!/usr/bin/env bash

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/common.sh
source "$SCRIPT_DIR/common.sh"
# shellcheck source=scripts/patch-manifest.sh
source "$SCRIPT_DIR/patch-manifest.sh"

OPENWRT_DIR="${1:-${OPENWRT_DIR:-}}"
PROFILE="${2:-}"
if [ -z "$OPENWRT_DIR" ] || [ -z "$PROFILE" ]; then
  die "用法: $0 <openwrt-dir> <profile>"
fi
need_dir "$OPENWRT_DIR"
profile_device "$PROFILE" > /dev/null

PROJECT_DIR="${PROJECT_DIR:-$(project_dir)}"
MANIFEST="$OPENWRT_DIR/.kernel-patches-manifest"
export LC_ALL=C

# 先撤销上一次应用的补丁，保证切换 profile、调整 ENABLE_WIFI_INIT_FIX 或
# 删除补丁文件后，源码树不会残留旧补丁。
patch_manifest_cleanup "$OPENWRT_DIR" "$MANIFEST" "$PROJECT_DIR"
: > "$MANIFEST"

patch_scopes=(common "$PROFILE")
if [ "$PROFILE" = photonicat2 ] && [ "${ENABLE_WIFI_INIT_FIX:-true}" = true ]; then
  patch_scopes+=(photonicat2/wifi-init)
fi

for scope in "${patch_scopes[@]}"; do
  for patch_file in "$PROJECT_DIR/patches/$scope/openwrt/"*.patch; do
    [ -f "$patch_file" ] || continue
    patch_manifest_apply "$OPENWRT_DIR" "$patch_file" "$MANIFEST" "OpenWrt 源码树"
  done
done
