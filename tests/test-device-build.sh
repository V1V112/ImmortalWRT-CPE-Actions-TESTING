#!/usr/bin/env bash

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
# shellcheck source=scripts/common.sh
source "$PROJECT_DIR/scripts/common.sh"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
m28c_dts=target/linux/rockchip/files/arch/arm64/boot/dts/rockchip/rk3528-mangopi-m28c.dts
# DTS 片段取自核对的 ImmortalWrt master 提交。
original="$SCRIPT_DIR/fixtures/m28c-fan-upstream.dts"

for profile in m28c photonicat2; do
  openwrt="$tmp/$profile"
  dts="$openwrt/$m28c_dts"
  mkdir -p "$(dirname "$dts")" "$openwrt/target/linux/generic/backport-6.18"
  cp "$original" "$dts"
  printf 'KERNEL_PATCHVER:=6.18\n' > "$openwrt/target/linux/rockchip/Makefile"

  bash "$PROJECT_DIR/scripts/generate-config.sh" "$openwrt" "$PROJECT_DIR/profiles/$profile"
  for package in kmod-mt7921e kmod-mt7922-firmware; do
    if [ "$profile" = photonicat2 ]; then
      grep -Fxq "CONFIG_PACKAGE_${package}=y" "$openwrt/.config" ||
        die "光影猫二代缺少 $package"
    elif grep -Eq "^CONFIG_PACKAGE_${package}=[ym]$" "$openwrt/.config"; then
      die "M28C 默认配置不应选择 $package"
    fi
  done

  bash "$PROJECT_DIR/scripts/stage-kernel-patches.sh" "$openwrt" "$profile"
  if [ "$profile" = m28c ]; then
    grep -Fq 'cooling-levels = <0 90 120 150 180 205 230 245 255>;' "$dts" ||
      die "M28C 风扇补丁未生效"
    grep -Fq 'trip-cpu-fan-full' "$dts" || die "M28C 缺少满速温控点"
  else
    cmp -s "$original" "$dts" || die "光影猫二代构建不应修改 M28C 风扇曲线"
  fi

  bash "$PROJECT_DIR/scripts/stage-bbrv3-patches.sh" "$openwrt"
  diff -r "$PROJECT_DIR/patches/common/bbrv3/kernel-6.18/bbr3" \
    "$openwrt/target/linux/generic/backport-6.18"
  BBR_VERSION_SOURCE_MODE=patch BBR_VERSION_RECORD_FILE="$openwrt/bbr-version" \
    bash "$PROJECT_DIR/scripts/show-bbr-version.sh" "$openwrt"
  IFS=$'\t' read -r bbr_version _ < "$openwrt/bbr-version"
  [ "$bbr_version" = 3 ] || die "$profile 未检测到 BBRv3"

  device="$(profile_device "$profile")"
  target="$openwrt/bin/targets/rockchip/armv8"
  mkdir -p "$target"
  name="immortalwrt-rockchip-armv8-${device}-squashfs-sysupgrade.img.gz"
  printf '示例镜像\n' > "$target/$name"
  hash="$(sha256sum "$target/$name")"
  jq -n --arg device "$device" --arg board "${device/_/,}" --arg name "$name" \
    --arg sha256 "${hash%% *}" '{
      target: "rockchip/armv8",
      profiles: {($device): {supported_devices: [$board], images: [{
        type: "sysupgrade", name: $name, sha256: $sha256
      }]}}
    }' > "$target/profiles.json"

  bash "$PROJECT_DIR/scripts/validate-build.sh" images "$openwrt" "$profile"
  if [ "$profile" = m28c ]; then
    other_profile=photonicat2
  else
    other_profile=m28c
  fi
  if bash "$PROJECT_DIR/scripts/validate-build.sh" images "$openwrt" "$other_profile" > /dev/null 2>&1; then
    die "$profile 的镜像使用 $other_profile 校验时应失败"
  fi
  other_device="$(profile_device "$other_profile")"
  other_image="$target/immortalwrt-rockchip-armv8-${other_device}-squashfs-sysupgrade.img.gz"
  cp "$target/$name" "$other_image"
  if bash "$PROJECT_DIR/scripts/validate-build.sh" images "$openwrt" "$profile" > /dev/null 2>&1; then
    die "同时存在 $other_profile 的镜像时应失败"
  fi
  rm "$other_image"
  printf '镜像已变化\n' >> "$target/$name"
  if bash "$PROJECT_DIR/scripts/validate-build.sh" images "$openwrt" "$profile" > /dev/null 2>&1; then
    die "$profile 的镜像校验和不符时应失败"
  fi
done

printf 'KERNEL_TESTING_PATCHVER := 6.12\n' >> "$openwrt/target/linux/rockchip/Makefile"
printf 'CONFIG_TESTING_KERNEL=y\n' > "$openwrt/.config"
mkdir "$openwrt/target/linux/generic/backport-6.12"
bash "$PROJECT_DIR/scripts/stage-bbrv3-patches.sh" "$openwrt"
diff -r "$PROJECT_DIR/patches/common/bbrv3/kernel-6.12/bbr3" \
  "$openwrt/target/linux/generic/backport-6.12"

log "设备补丁和镜像校验回归测试通过"
