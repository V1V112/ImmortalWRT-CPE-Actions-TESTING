#!/usr/bin/env bash

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/common.sh
source "$SCRIPT_DIR/common.sh"

OPENWRT_DIR="${1:-${OPENWRT_DIR:-}}"
PROFILE="${2:-}"
if [ -z "$OPENWRT_DIR" ] || [ -z "$PROFILE" ]; then
  die "用法: $0 <openwrt-dir> <profile>"
fi
need_dir "$OPENWRT_DIR"
profile_device "$PROFILE" > /dev/null

PROJECT_DIR="${PROJECT_DIR:-$(project_dir)}"
export LC_ALL=C

patch_scopes=(common "$PROFILE")
if [ "$PROFILE" = photonicat2 ] && [ "${ENABLE_WIFI_INIT_FIX:-true}" = true ]; then
  patch_scopes+=(photonicat2/wifi-init)
fi

for scope in "${patch_scopes[@]}"; do
  for patch_file in "$PROJECT_DIR/patches/$scope/openwrt/"*.patch; do
    [ -f "$patch_file" ] || continue
    log "正在应用 OpenWrt 源码树补丁: ${patch_file#"$PROJECT_DIR"/}"
    patch -d "$OPENWRT_DIR" -p1 --batch --forward < "$patch_file"
  done
done
