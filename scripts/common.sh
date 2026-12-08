#!/usr/bin/env bash

set -euo pipefail

project_dir() {
  cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd
}

log() {
  printf '\033[1;34m==>\033[0m %s\n' "$*"
}

warn() {
  printf '\033[1;33m警告:\033[0m %s\n' "$*" >&2
}

die() {
  printf '\033[1;31m错误:\033[0m %s\n' "$*" >&2
  exit 1
}

need_dir() {
  local dir="$1"
  [ -d "$dir" ] || die "目录不存在: $dir"
}

need_file() {
  local file="$1"
  [ -f "$file" ] || die "文件不存在: $file"
}

sha256_of() {
  local file="$1"
  need_file "$file"
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$file" | awk '{print $1}'
  elif command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "$file" | awk '{print $1}'
  else
    die "缺少 sha256sum 或 shasum，无法计算文件哈希"
  fi
}

profile_device() {
  case "$1" in
    m28c) printf '%s\n' widora_mangopi-m28c ;;
    photonicat2) printf '%s\n' ariaboard_photonicat2 ;;
    *) die "不支持的构建配置：$1（可选：m28c、photonicat2）" ;;
  esac
}

rockchip_kernel_patchver() {
  local openwrt_dir="$1"
  local key=KERNEL_PATCHVER
  local version

  if [ -f "$openwrt_dir/.config" ] && grep -Fxq 'CONFIG_TESTING_KERNEL=y' "$openwrt_dir/.config"; then
    key=KERNEL_TESTING_PATCHVER
  fi
  need_file "$openwrt_dir/target/linux/rockchip/Makefile"
  version="$(awk -v key="$key" '
    $0 ~ ("^[[:space:]]*" key "[[:space:]]*:?[[:space:]]*=") {
      sub(/^[^=]*=[[:space:]]*/, "")
      print $1
      exit
    }
  ' "$openwrt_dir/target/linux/rockchip/Makefile")"
  [[ "$version" =~ ^[0-9]+\.[0-9]+$ ]] || die "无法检测 rockchip $key"
  printf '%s\n' "$version"
}
