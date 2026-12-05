#!/usr/bin/env bash

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
COMMON_PACKAGES="$PROJECT_DIR/profiles/common/packages.txt"
SOURCES="$PROJECT_DIR/feeds/package-sources.conf"
PREPARE_SCRIPT="$PROJECT_DIR/scripts/prepare-packages.sh"
LEGACY_MARKER="$PROJECT_DIR/local-packages/mt5700webui-openwrt-server-main/.disabled"

fail() {
  printf '失败：%s\n' "$*" >&2
  exit 1
}

assert_common_line() {
  local line="$1"
  grep -Fqx -- "$line" "$COMMON_PACKAGES" || fail "profiles/common/packages.txt 缺少: $line"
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

required_packages=(
  kmod-usb-serial-option
  kmod-usb-net-cdc-ncm
  kmod-usb-net-cdc-ether
  luci-app-mt5700m
  luci-i18n-mt5700m-zh-cn
  mt5700m-transport
)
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
  at-webserver
  luci-app-at-webserver
  luci-i18n-at-webserver-zh-cn
)
for package in "${required_packages[@]}"; do
  assert_common_line "$package"
done
for package in "${retired_packages[@]}"; do
  assert_common_line "-$package"
done

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
for profile in m28c photonicat2; do
  bash "$PROJECT_DIR/scripts/generate-config.sh" "$tmp" "$PROJECT_DIR/profiles/$profile"
  config="$tmp/.config"
  for package in "${required_packages[@]}"; do
    grep -Fxq "CONFIG_PACKAGE_${package}=y" "$config" || fail "$profile 未选择 $package"
  done
  for package in "${retired_packages[@]}"; do
    grep -Fxq "# CONFIG_PACKAGE_${package} is not set" "$config" ||
      fail "$profile 未禁用 $package"
  done

  if [ "$profile" = photonicat2 ]; then
    # 此设备的软件包由上游设备定义在 make defconfig 时选中。
    printf 'CONFIG_PACKAGE_kmod-photonicat-pm=y\n' >> "$config"
  fi
  bash "$PROJECT_DIR/scripts/validate-build.sh" config "$tmp" "$profile"

  if [ "$profile" = photonicat2 ]; then
    cp "$config" "$tmp/requested-config"
    bash "$PROJECT_DIR/scripts/validate-build.sh" config "$tmp" "$profile" "$tmp/requested-config"
    for package in pcat-manager pcat2-display-mini luci-app-photonicat2; do
      grep -Fxq "CONFIG_PACKAGE_${package}=y" "$tmp/requested-config" ||
        fail "光影猫二代未默认内置 $package"
      sed "/^CONFIG_PACKAGE_${package}=y$/d" "$tmp/requested-config" > "$config"
      if bash "$PROJECT_DIR/scripts/validate-build.sh" config "$tmp" "$profile" "$tmp/requested-config" > /dev/null 2>&1; then
        fail "defconfig 丢失 $package 时应校验失败"
      fi
    done
    mv "$tmp/requested-config" "$config"
  else
    cp "$config" "$tmp/m28c-config"
    printf 'CONFIG_PACKAGE_pcat-manager=y\n' >> "$config"
    if bash "$PROJECT_DIR/scripts/validate-build.sh" config "$tmp" "$profile" > /dev/null 2>&1; then
      fail "M28C 内置光影猫二代软件包时应校验失败"
    fi
    mv "$tmp/m28c-config" "$config"
  fi

  for package in "${required_packages[@]}"; do
    sed "/^CONFIG_PACKAGE_${package}=y$/d" "$config" > "$tmp/config.missing"
    mv "$config" "$tmp/config.original"
    mv "$tmp/config.missing" "$config"
    if bash "$PROJECT_DIR/scripts/validate-build.sh" config "$tmp" "$profile" > /dev/null 2>&1; then
      fail "$profile 的配置缺少 $package 时应校验失败"
    fi
    mv "$tmp/config.original" "$config"
  done
done

if bash "$PROJECT_DIR/scripts/validate-build.sh" config "$tmp" m28c > /dev/null 2>&1; then
  fail "用 m28c 校验 photonicat2 的配置时应失败"
fi

assert_source \
  mt5700m \
  https://github.com/V1V112/luci-app-mt5700m.git \
  main \
  package/custom/luci-app-mt5700m \
  luci-app-mt5700m

assert_source \
  mt5700m-transport \
  https://github.com/V1V112/luci-app-mt5700m.git \
  main \
  package/custom/mt5700m-transport \
  mt5700m-transport

if grep -Eq '^mt5700m-(at-daemon|sms-tool|deps-version|deps-license)[[:space:]]' "$SOURCES"; then
  fail "仍在克隆旧版 MT5700M 依赖"
fi

if grep -Eq '^qmodem[[:space:]]' "$SOURCES"; then
  fail "仍在克隆完整 QModem 源码"
fi

[ -f "$LEGACY_MARKER" ] || fail "旧 MT5700 WebUI 缺少 .disabled 标记"
grep -Fq "remove_if_exists \"\$CUSTOM_DIR/qmodem\"" "$PREPARE_SCRIPT" \
  || fail "prepare-packages.sh 未清理旧 QModem 源码目录"
grep -Fq "remove_if_exists \"\$CUSTOM_DIR/mt5700m-deps\"" "$PREPARE_SCRIPT" \
  || fail "prepare-packages.sh 未清理旧 MT5700M 依赖目录"
if grep -Fq 'customize_qmodem_menu' "$PREPARE_SCRIPT"; then
  fail "prepare-packages.sh 仍包含 QModem 菜单定制"
fi

printf '双设备 MT5700M 软件包与配置校验通过\n'
