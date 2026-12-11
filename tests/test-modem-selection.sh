#!/usr/bin/env bash

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
COMMON_PACKAGES="$PROJECT_DIR/profiles/common/packages.txt"
M28C_PACKAGES="$PROJECT_DIR/profiles/m28c/packages.txt"
PCAT2_PACKAGES="$PROJECT_DIR/profiles/photonicat2/packages.txt"
SOURCES="$PROJECT_DIR/feeds/package-sources.conf"
PREPARE_SCRIPT="$PROJECT_DIR/scripts/prepare-packages.sh"
LEGACY_MARKER="$PROJECT_DIR/local-packages/mt5700webui-openwrt-server-main/.disabled"

# M28C 选 QModem Next，光影猫二代保留 MT5700M。
qmodem_packages=(
  qmodem
  luci-app-qmodem-next
  luci-i18n-qmodem-next-zh-cn
  sms-forwarder-next
)
mt5700m_packages=(
  luci-app-mt5700m
  luci-i18n-mt5700m-zh-cn
  mt5700m-transport
)
# 光影猫二代需要显式关闭的 QModem 主程序、LuCI、附属服务和底层组件。
qmodem_retired=(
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

fail() {
  printf '失败：%s\n' "$*" >&2
  exit 1
}

assert_line() {
  local file="$1" line="$2"
  grep -Fqx -- "$line" "$file" || fail "${file#"$PROJECT_DIR"/} 缺少: $line"
}

assert_no_line() {
  local file="$1" line="$2"
  if grep -Fqx -- "$line" "$file"; then
    fail "${file#"$PROJECT_DIR"/} 不应包含: $line"
  fi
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

for package in "${qmodem_packages[@]}"; do
  assert_line "$M28C_PACKAGES" "$package"
  assert_line "$PCAT2_PACKAGES" "-$package"
done
for package in "${mt5700m_packages[@]}"; do
  assert_line "$M28C_PACKAGES" "-$package"
  assert_line "$PCAT2_PACKAGES" "$package"
done
for package in "${qmodem_retired[@]}"; do
  assert_line "$PCAT2_PACKAGES" "-$package"
done

# 共用清单只保留驱动，不硬编码任一设备的管理插件。
for package in "${qmodem_packages[@]}" "${mt5700m_packages[@]}"; do
  assert_no_line "$COMMON_PACKAGES" "$package"
  assert_no_line "$COMMON_PACKAGES" "-$package"
done

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
for profile in m28c photonicat2; do
  bash "$PROJECT_DIR/scripts/generate-config.sh" "$tmp" "$PROJECT_DIR/profiles/$profile"
  config="$tmp/.config"

  case "$profile" in
    m28c)
      required_packages=("${qmodem_packages[@]}")
      retired_packages=("${mt5700m_packages[@]}")
      ;;
    photonicat2)
      required_packages=("${mt5700m_packages[@]}")
      retired_packages=("${qmodem_packages[@]}" "${qmodem_retired[@]}")
      ;;
  esac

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
  qmodem \
  https://github.com/FUjr/QModem.git \
  main \
  package/custom/qmodem \
  .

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

[ -f "$LEGACY_MARKER" ] || fail "旧 MT5700 WebUI 缺少 .disabled 标记"
if grep -Fq "remove_if_exists \"\$CUSTOM_DIR/qmodem\"" "$PREPARE_SCRIPT"; then
  fail "prepare-packages.sh 不应在克隆前删除 QModem 源码目录"
fi
grep -Fq "remove_if_exists \"\$CUSTOM_DIR/mt5700m-deps\"" "$PREPARE_SCRIPT" \
  || fail "prepare-packages.sh 未清理旧 MT5700M 依赖目录"
if grep -Fq 'customize_qmodem_menu' "$PREPARE_SCRIPT"; then
  fail "prepare-packages.sh 仍包含 QModem 菜单定制"
fi

printf 'M28C QModem Next / 光影猫二代 MT5700M 软件包与配置校验通过\n'
