#!/usr/bin/env bash

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/common.sh
source "$SCRIPT_DIR/common.sh"

[ "$#" -eq 3 ] || [ "$#" -eq 4 ] ||
  die "用法: $0 <config|images|bbr> <openwrt-dir> <profile> [requested-config]"
OPENWRT_DIR="$2"
PROFILE="$3"
device="$(profile_device "$PROFILE")"
REQUESTED_CONFIG="${4:-}"
pcat2_packages=(pcat-manager pcat2-display-mini luci-app-photonicat2)
qosmate_packages=(qosmate luci-app-qosmate luci-i18n-qosmate-zh-cn)

QOSMATE_ENABLED=false
case "${ENABLE_QOSMATE:-false}" in
  true|1|yes) QOSMATE_ENABLED=true ;;
  false|0|no) QOSMATE_ENABLED=false ;;
  *) die "ENABLE_QOSMATE 只接受 true 或 false：${ENABLE_QOSMATE:-}" ;;
esac

check_photonicat2_config() {
  local config="$1" package requested

  if [ -n "$REQUESTED_CONFIG" ]; then
    need_file "$REQUESTED_CONFIG"
  fi

  for package in "${pcat2_packages[@]}"; do
    if [ "$PROFILE" != photonicat2 ]; then
      if grep -Eq "^CONFIG_PACKAGE_${package}=[ym]$" "$config"; then
        die "$PROFILE 不支持 $package"
      fi
      continue
    fi
    [ -n "$REQUESTED_CONFIG" ] || continue
    requested="$(awk -v symbol="CONFIG_PACKAGE_${package}" '
      $0 == "# " symbol " is not set" { value = "" }
      index($0, symbol "=") == 1 { value = $0 }
      END { print value }
    ' "$REQUESTED_CONFIG")"
    case "$requested" in
      *=y|*=m)
        grep -Fxq "$requested" "$config" || die "make defconfig 后缺少 $requested"
        ;;
    esac
  done
}

validate_config() {
  local config="$OPENWRT_DIR/.config"
  local device_package package setting
  local -a modem_packages retired_packages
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
    m28c)
      device_package=kmod-hwmon-pwmfan
      modem_packages=(qmodem luci-app-qmodem-next luci-i18n-qmodem-next-zh-cn sms-forwarder-next)
      retired_packages=(luci-app-mt5700m luci-i18n-mt5700m-zh-cn mt5700m-transport)
      ;;
    photonicat2)
      device_package=kmod-photonicat-pm
      modem_packages=(luci-app-mt5700m luci-i18n-mt5700m-zh-cn mt5700m-transport)
      retired_packages=(
        ubus-at-daemon
        sms-tool_q
        qmodem
        luci-app-qmodem
        luci-app-qmodem-next
        luci-i18n-qmodem-next-zh-cn
        sms-forwarder-next
        modem_scan
        tom_modem
        qmodem_monitor
      )
      ;;
  esac
  retired_packages+=(at-webserver luci-app-at-webserver luci-i18n-at-webserver-zh-cn)

  for package in \
    "$device_package" \
    kmod-usb-serial-option \
    kmod-usb-net-cdc-ncm \
    kmod-usb-net-cdc-ether \
    luci-i18n-base-zh-cn \
    "${modem_packages[@]}"; do
    grep -Fxq "CONFIG_PACKAGE_${package}=y" "$config" ||
      die "make defconfig 后未内置 $package"
  done

  for package in "${retired_packages[@]}"; do
    if grep -Eq "^CONFIG_PACKAGE_${package}=(y|m)$" "$config"; then
      die "模块管理插件 $package 不应被 $PROFILE 选中"
    fi
  done

  # QoSmate 三件套由 enable_qosmate 开关控制；翻译包由 patches/common/qosmate 的补丁提供。
  if [ "$QOSMATE_ENABLED" = true ]; then
    for package in "${qosmate_packages[@]}"; do
      grep -Fxq "CONFIG_PACKAGE_${package}=y" "$config" ||
        die "make defconfig 后未内置 $package"
    done
  else
    for package in "${qosmate_packages[@]}"; do
      if grep -Eq "^CONFIG_PACKAGE_${package}=(y|m)$" "$config"; then
        die "enable_qosmate=false，但 make defconfig 后选中了 $package"
      fi
    done
  fi

  check_photonicat2_config "$config"
  log "已核对 $PROFILE ($device) 的构建配置"
}

check_photonicat2_manifest() {
  local target_dir="$1" config="$OPENWRT_DIR/.config" package manifest
  local expected=()

  [ "$PROFILE" = photonicat2 ] && [ -f "$config" ] || return 0
  for package in "${pcat2_packages[@]}"; do
    if grep -Fxq "CONFIG_PACKAGE_${package}=y" "$config"; then
      expected+=("$package")
    fi
  done
  [ "${#expected[@]}" -gt 0 ] || return 0

  for manifest in "$target_dir/"*.manifest; do
    [ -f "$manifest" ] || continue
    if awk -v packages="${expected[*]}" '
      BEGIN { count = split(packages, expected); for (i=1; i<=count; i++) needed[expected[i]] = 1 }
      $1 in needed { delete needed[$1]; count-- }
      END { exit (count > 0) }
    ' "$manifest"; then
      log "镜像 manifest 已包含 ${expected[*]}"
      return 0
    fi
  done
  die "镜像 manifest 缺少已选择的光影猫二代软件包：${expected[*]}"
}

check_qosmate_manifest() {
  local target_dir="$1" manifest package
  local -a manifests=()

  for manifest in "$target_dir/"*.manifest; do
    [ -f "$manifest" ] || continue
    manifests+=("$manifest")
  done

  if [ "$QOSMATE_ENABLED" = true ]; then
    [ "${#manifests[@]}" -gt 0 ] ||
      die "未找到镜像 manifest，无法核对 QoSmate 软件包"
    for manifest in "${manifests[@]}"; do
      if awk -v packages="${qosmate_packages[*]}" '
        BEGIN { count = split(packages, expected); for (i = 1; i <= count; i++) needed[expected[i]] = 1 }
        $1 in needed { delete needed[$1]; count-- }
        END { exit (count > 0) }
      ' "$manifest"; then
        log "镜像 manifest 已包含 ${qosmate_packages[*]}"
        return 0
      fi
    done
    die "镜像 manifest 缺少已启用的 QoSmate 软件包：${qosmate_packages[*]}"
  fi

  for manifest in "${manifests[@]}"; do
    for package in "${qosmate_packages[@]}"; do
      if awk -v package="$package" '$1 == package { found = 1 } END { exit !found }' "$manifest"; then
        die "enable_qosmate=false，但镜像 manifest 包含 $package"
      fi
    done
  done
  log "已核对镜像 manifest 未包含 QoSmate 软件包"
}

check_bbr_kernel() {
  local candidate config linux_dir=""
  local bbrv3_enabled="${BBRV3_ENABLED:-true}"
  local version_label=3
  local -a candidates=()

  case "$bbrv3_enabled" in
    true|1|yes) bbrv3_enabled=true ;;
    *) bbrv3_enabled=false; version_label=1 ;;
  esac

  while IFS= read -r candidate; do
    candidates+=("$candidate")
  done < <(find "$OPENWRT_DIR/build_dir" -maxdepth 3 -type d \
    -path '*/linux-rockchip_*/linux-*' 2>/dev/null | LC_ALL=C sort)

  if [ "${#candidates[@]}" -eq 0 ]; then
    die "未找到 rockchip 内核构建目录，无法校验 BBR 内核配置"
  fi
  linux_dir="${candidates[0]}"
  config="$linux_dir/.config"
  need_file "$config"

  if ! grep -Eq '^CONFIG_TCP_CONG_BBR=[my]$' "$config"; then
    die "内核配置未启用 CONFIG_TCP_CONG_BBR：$config"
  fi
  [ -f "$linux_dir/net/ipv4/tcp_bbr.ko" ] ||
    die "未生成 tcp_bbr.ko，kmod-tcp-bbr 无法打包：$linux_dir"

  case "$bbrv3_enabled" in
    true)
      grep -Fxq '# CONFIG_TCP_CONG_BBR1 is not set' "$config" ||
        die "BBRv3 构建必须禁用 CONFIG_TCP_CONG_BBR1：$config"
      [ ! -e "$linux_dir/net/ipv4/tcp_bbr1.ko" ] ||
        die "BBRv3 构建不应生成 tcp_bbr1.ko：$linux_dir"
      grep -Eq '^#define[[:space:]]+BBR_VERSION[[:space:]]+3[[:space:]]*$' \
        "$linux_dir/net/ipv4/tcp_bbr.c" ||
        die "目标内核源码的 BBR_VERSION 不是 3：$linux_dir/net/ipv4/tcp_bbr.c"
      ;;
    *)
      [ ! -e "$linux_dir/net/ipv4/tcp_bbr1.ko" ] ||
        die "禁用 BBRv3 时不应生成 tcp_bbr1.ko：$linux_dir"
      if grep -Eq '^#define[[:space:]]+BBR_VERSION[[:space:]]+[0-9]+' \
        "$linux_dir/net/ipv4/tcp_bbr.c"; then
        die "禁用 BBRv3 时内核源码不应包含 BBR_VERSION：$linux_dir/net/ipv4/tcp_bbr.c"
      fi
      ;;
  esac
  log "已核对 BBR 内核模块与配置（BBR_VERSION=$version_label）"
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
  check_photonicat2_manifest "$target_dir"
  check_qosmate_manifest "$target_dir"
}

case "$1" in
  config) validate_config ;;
  images) validate_images ;;
  bbr) check_bbr_kernel ;;
  *) die "不支持的校验类型：$1" ;;
esac
