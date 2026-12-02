#!/usr/bin/env bash

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/common.sh
source "$SCRIPT_DIR/common.sh"

[ "$#" -eq 3 ] || die "用法: $0 <config|images> <openwrt-dir> <profile>"
OPENWRT_DIR="$2"
PROFILE="$3"
device="$(profile_device "$PROFILE")"

validate_config() {
  local config="$OPENWRT_DIR/.config"
  local device_package package setting
  local target_symbol="CONFIG_TARGET_rockchip_armv8_DEVICE_${device}=y"
  need_file "$config"

  for setting in \
    CONFIG_TARGET_rockchip=y \
    CONFIG_TARGET_rockchip_armv8=y \
    'CONFIG_TARGET_BOARD="rockchip"' \
    'CONFIG_TARGET_SUBTARGET="armv8"' \
    "CONFIG_TARGET_PROFILE=\"DEVICE_${device}\"" \
    CONFIG_JSON_OVERVIEW_IMAGE_INFO=y \
    CONFIG_LUCI_LANG_zh_Hans=y; do
    grep -Fxq "$setting" "$config" || die "make defconfig 后缺少 $setting"
  done

  if grep -Fxq 'CONFIG_TARGET_MULTI_PROFILE=y' "$config" ||
    [ "$(grep -E '^CONFIG_TARGET_rockchip_armv8_DEVICE_.+=y$' "$config")" != "$target_symbol" ]; then
    die "make defconfig 后应当只选中 $device"
  fi

  case "$PROFILE" in
    m28c) device_package=kmod-hwmon-pwmfan ;;
    photonicat2) device_package=kmod-photonicat-pm ;;
  esac
  for package in \
    "$device_package" \
    kmod-usb-serial-option \
    kmod-usb-net-cdc-ncm \
    kmod-usb-net-cdc-ether \
    luci-app-mt5700m \
    luci-i18n-mt5700m-zh-cn \
    mt5700m-transport \
    luci-i18n-base-zh-cn; do
    grep -Fxq "CONFIG_PACKAGE_${package}=y" "$config" ||
      die "make defconfig 后未内置 $package"
  done

  for package in \
    ubus-at-daemon \
    sms-tool_q \
    qmodem \
    luci-app-qmodem \
    luci-app-qmodem-next \
    luci-i18n-qmodem-next-zh-cn \
    sms-forwarder-next \
    modem_scan \
    tom_modem \
    qmodem_monitor \
    at-webserver \
    luci-app-at-webserver \
    luci-i18n-at-webserver-zh-cn; do
    if grep -Eq "^CONFIG_PACKAGE_${package}=(y|m)$" "$config"; then
      die "已禁用的旧组件 $package 仍被选中"
    fi
  done
  log "已核对 $PROFILE ($device) 的构建配置"
}

validate_images() {
  local target_dir="$OPENWRT_DIR/bin/targets/rockchip/armv8"
  local images names name hash actual image
  need_file "$target_dir/profiles.json"

  images="$(jq -er --arg device "$device" --arg board "${device/_/,}" '
    select(.target == "rockchip/armv8" and (.profiles | keys == [$device]))
    | .profiles[$device]
    | select(.supported_devices | index($board))
    | .images[]
    | select(.type == "sysupgrade")
    | [.name, .sha256] | @tsv
  ' "$target_dir/profiles.json")" || die "profiles.json 中缺少 $device 的单设备 sysupgrade 镜像"

  while IFS=$'\t' read -r name hash; do
    case "$name" in
      */*) die "镜像文件名包含路径：$name" ;;
      *"-${device}-"*-sysupgrade.img.gz) ;;
      *) die "镜像型号应为 $device：$name" ;;
    esac
    image="$target_dir/$name"
    [ -s "$image" ] || die "镜像不存在或为空：$name"
    actual="$(sha256sum "$image")"
    [ "${actual%% *}" = "$hash" ] || die "镜像 SHA256 与 profiles.json 不符：$name"
    log "已核对镜像：$name"
  done <<< "$images"

  names="$(cut -f1 <<< "$images")"
  for image in "$target_dir/"*-sysupgrade.img.gz; do
    name="${image##*/}"
    if ! grep -Fxq -- "$name" <<< "$names"; then
      die "发现未在 profiles.json 中声明的镜像：$name"
    fi
  done
}

case "$1" in
  config) validate_config ;;
  images) validate_images ;;
  *) die "不支持的校验类型：$1" ;;
esac
