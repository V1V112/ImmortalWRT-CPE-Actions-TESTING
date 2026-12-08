#!/usr/bin/env bash

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/common.sh
source "$SCRIPT_DIR/common.sh"

OPENWRT_DIR="${1:-${OPENWRT_DIR:-}}"
if [ -z "$OPENWRT_DIR" ]; then
  die "用法: $0 <openwrt-dir>"
fi
need_dir "$OPENWRT_DIR"

BBRV3_ENABLED="${BBRV3_ENABLED:-true}"
case "$BBRV3_ENABLED" in
  true|1|yes) BBRV3_ENABLED=true ;;
  false|0|no) BBRV3_ENABLED=false ;;
  *) die "BBRV3_ENABLED 只接受 true 或 false：$BBRV3_ENABLED" ;;
esac

export LC_ALL=C
kernel_patchver="$(rockchip_kernel_patchver "$OPENWRT_DIR")"
details_file="$OPENWRT_DIR/target/linux/generic/kernel-$kernel_patchver"
need_file "$details_file"

kernel_detail_value() {
  local file="$1"
  local key="$2"

  awk -v key="$key" '
    {
      line = $0
      sub(/^[[:space:]]+/, "", line)
      if (index(line, key) != 1)
        next
      rest = substr(line, length(key) + 1)
      if (rest !~ /^[[:space:]]*=/)
        next
      sub(/^[[:space:]]*=[[:space:]]*/, "", rest)
      sub(/[[:space:]]+$/, "", rest)
      print rest
      exit
    }
  ' "$file"
}

version_suffix="$(kernel_detail_value "$details_file" "LINUX_VERSION-$kernel_patchver")"
if [ -z "$version_suffix" ]; then
  die "无法从 ${details_file#"$OPENWRT_DIR"/} 读取 LINUX_VERSION-$kernel_patchver"
fi
full_version="$kernel_patchver$version_suffix"
expected_hash="$(kernel_detail_value "$details_file" "LINUX_KERNEL_HASH-$full_version")"

cache_dir="${KERNEL_PRECHECK_CACHE:-$OPENWRT_DIR/dl}"
tarball="${KERNEL_PRECHECK_TARBALL:-$cache_dir/linux-$full_version.tar.xz}"
kernel_url="https://cdn.kernel.org/pub/linux/kernel/v${full_version%%.*}.x/linux-$full_version.tar.xz"

download_file() {
  local url="$1"
  local target="$2"

  mkdir -p "$(dirname "$target")"
  log "下载源码包: $url"
  if command -v curl >/dev/null 2>&1; then
    curl -fsSL --retry 3 --connect-timeout 20 -o "$target.part" "$url" ||
      die "下载源码包失败: $url"
  elif command -v wget >/dev/null 2>&1; then
    wget -q -O "$target.part" "$url" ||
      die "下载源码包失败: $url"
  else
    die "缺少 curl/wget，无法下载源码包: $url"
  fi
  mv "$target.part" "$target"
}

download_tarball() {
  download_file "$kernel_url" "$1"
}

if [ -z "${KERNEL_PRECHECK_TARBALL:-}" ] && [ ! -f "$tarball" ]; then
  download_tarball "$tarball"
fi
need_file "$tarball"

if [ -n "$expected_hash" ] && [ "$expected_hash" != x ]; then
  actual_hash="$(sha256_of "$tarball")"
  if [ "$actual_hash" != "$expected_hash" ]; then
    die "内核源码包 SHA256 不符: $tarball（期望 $expected_hash，实际 $actual_hash）"
  fi
  log "内核源码包 SHA256 校验通过: $full_version"
else
  warn "kernel-$kernel_patchver 未提供 LINUX_KERNEL_HASH-$full_version，跳过源码包哈希校验"
fi

tmp="$(mktemp -d "${TMPDIR:-/tmp}/kernel-precheck.XXXXXX")"
cleanup() {
  if [ "${KERNEL_PRECHECK_KEEP:-0}" = 1 ]; then
    printf '保留内核预检目录: %s\n' "$tmp"
  else
    rm -rf "$tmp"
  fi
}
trap cleanup EXIT

tree="$tmp/linux"
mkdir -p "$tree"
log "解压内核源码: $tarball"
tar -xf "$tarball" -C "$tree" --strip-components=1 ||
  die "解压内核源码包失败: $tarball"
[ -f "$tree/Makefile" ] || die "解压后的内核源码目录不完整: $tree"

for overlay in "$OPENWRT_DIR/target/linux/generic/files" "$OPENWRT_DIR/target/linux/rockchip/files"; do
  [ -d "$overlay" ] || continue
  cp -fpR "$overlay/." "$tree/"
done
log "已叠加 generic/rockchip 的文件覆盖层"

applied=0
report_failure() {
  local patch_file="$1"
  local out="$2"
  local rej

  {
    printf '\n======== 内核补丁预检失败 ========\n'
    printf '内核版本: %s\n' "$full_version"
    printf '补丁文件: %s\n' "${patch_file#"$OPENWRT_DIR"/}"
    printf '源码目录: %s\n' "$tree"
    printf '%s\n' '---- patch 输出 ----'
    printf '%s\n' "$out"
  } >&2

  while IFS= read -r -d '' rej; do
    printf '%s\n' "---- 拒绝块: ${rej#"$tree"/} ----" >&2
    sed -n '1,80p' "$rej" >&2
  done < <(find "$tree" -name '*.rej' -print0)
  die "内核补丁兼容性预检失败：${patch_file#"$OPENWRT_DIR"/}（内核 $full_version）"
}

apply_patch_file() {
  local patch_file="$1"
  local out rc

  set +e
  out="$(patch -p1 -f -d "$tree" < "$patch_file" 2>&1)"
  rc=$?
  set -e
  if [ "$rc" -ne 0 ]; then
    report_failure "$patch_file" "$out"
  fi
  case "$out" in
    *"with fuzz"*)
      warn "补丁使用了模糊匹配（fuzz）：${patch_file#"$OPENWRT_DIR"/}"
      ;;
  esac
  applied=$((applied + 1))
  if [ "${KERNEL_PRECHECK_VERBOSE:-0}" = 1 ]; then
    printf '  [%d] %s\n' "$applied" "${patch_file#"$OPENWRT_DIR"/}"
  fi
}

apply_patch_dir() {
  local dir="$1"
  local source_file
  local -a patches=()

  [ -d "$dir" ] || return 0
  if [ -s "$dir/series" ]; then
    while IFS= read -r source_file; do
      source_file="${source_file%%#*}"
      source_file="${source_file//$'\r'/}"
      source_file="${source_file//[[:space:]]/}"
      [ -n "$source_file" ] || continue
      need_file "$dir/$source_file"
      patches+=("$dir/$source_file")
    done < "$dir/series"
  else
    for source_file in "$dir"/*.patch; do
      [ -f "$source_file" ] || continue
      patches+=("$source_file")
    done
  fi

  if [ "${#patches[@]}" -eq 0 ]; then
    return 0
  fi
  for source_file in "${patches[@]}"; do
    apply_patch_file "$source_file"
  done
}

log "开始内核 $full_version 补丁兼容性预检"
patch_dirs=(
  "$OPENWRT_DIR/target/linux/generic/backport-$kernel_patchver"
  "$OPENWRT_DIR/target/linux/generic/pending-$kernel_patchver"
  "$OPENWRT_DIR/target/linux/generic/hack-$kernel_patchver"
)
platform_dir="$OPENWRT_DIR/target/linux/rockchip/patches-$kernel_patchver"
if [ ! -d "$platform_dir" ]; then
  platform_dir="$OPENWRT_DIR/target/linux/rockchip/patches"
fi
patch_dirs+=("$platform_dir")

for patch_dir in "${patch_dirs[@]}"; do
  apply_patch_dir "$patch_dir"
done

if [ "$BBRV3_ENABLED" = true ]; then
  grep -Eq '^#define[[:space:]]+BBR_VERSION[[:space:]]+3[[:space:]]*$' "$tree/net/ipv4/tcp_bbr.c" ||
    die "应用补丁后 tcp_bbr.c 中没有 BBR_VERSION 3，BBRv3 补丁未正确生效"
  grep -Eq '^[[:space:]]*\.name[[:space:]]*=[[:space:]]*"bbr",' "$tree/net/ipv4/tcp_bbr.c" ||
    die "BBRv3 的 tcp_bbr.c 未注册 bbr 算法名"
  [ -f "$tree/net/ipv4/tcp_bbr1.c" ] ||
    die "BBRv3 补丁缺少 net/ipv4/tcp_bbr1.c"
  grep -Eq '^config TCP_CONG_BBR1$' "$tree/net/ipv4/Kconfig" ||
    die "BBRv3 补丁的 net/ipv4/Kconfig 中缺少 TCP_CONG_BBR1"
  generic_config="$OPENWRT_DIR/target/linux/generic/config-$kernel_patchver"
  need_file "$generic_config"
  grep -Fxq '# CONFIG_TCP_CONG_BBR1 is not set' "$generic_config" ||
    die "config-$kernel_patchver 未显式禁用 CONFIG_TCP_CONG_BBR1；内核配置会因新符号交互提示而失败"
  log "BBRv3 检查通过：BBR_VERSION=3，算法名 bbr，CONFIG_TCP_CONG_BBR1 已禁用"
fi

check_iproute2_patches() {
  local pkg_dir="$OPENWRT_DIR/package/network/utils/iproute2"
  local patches_dir="$pkg_dir/patches"
  local makefile="$pkg_dir/Makefile"
  local version expected_ip_hash tarball ip_src patch_file out rc count=0
  local rej_file
  local -a bbr_patches=()

  [ -f "$makefile" ] && [ -d "$patches_dir" ] || return 0
  for patch_file in "$patches_dir"/*.patch; do
    [ -f "$patch_file" ] || continue
    case "${patch_file##*/}" in
      *BBR*|*bbr*) bbr_patches+=("$patch_file") ;;
    esac
  done
  if [ "${#bbr_patches[@]}" -eq 0 ]; then
    return 0
  fi

  version="$(sed -n 's/^PKG_VERSION[[:space:]]*:=[[:space:]]*//p' "$makefile" | head -n1)"
  if [ -z "$version" ]; then
    warn "无法读取 iproute2 版本，跳过 BBRv3 诊断补丁预检"
    return 0
  fi
  tarball="$OPENWRT_DIR/dl/iproute2-$version.tar.xz"
  if [ ! -f "$tarball" ]; then
    if [ "${KERNEL_PRECHECK_DOWNLOAD_IPROUTE2:-0}" = 1 ]; then
      download_file "https://cdn.kernel.org/pub/linux/utils/net/iproute2/iproute2-$version.tar.xz" "$tarball"
    else
      warn "dl/ 中没有 iproute2-$version.tar.xz，跳过 BBRv3 诊断补丁预检"
      return 0
    fi
  fi
  expected_ip_hash="$(sed -n 's/^PKG_HASH[[:space:]]*:=[[:space:]]*//p' "$makefile" | head -n1)"
  if [ -n "$expected_ip_hash" ] && [ "$(sha256_of "$tarball")" != "$expected_ip_hash" ]; then
    die "iproute2 源码包 SHA256 与 Makefile 不符: $tarball"
  fi

  ip_src="$tmp/iproute2"
  rm -rf "$ip_src"
  mkdir -p "$ip_src"
  tar -xf "$tarball" -C "$ip_src" --strip-components=1 ||
    die "解压 iproute2 源码包失败: $tarball"

  for patch_file in "$patches_dir"/*.patch; do
    [ -f "$patch_file" ] || continue
    set +e
    out="$(patch -p1 -f -d "$ip_src" < "$patch_file" 2>&1)"
    rc=$?
    set -e
    if [ "$rc" -ne 0 ]; then
      {
        printf '\n======== iproute2 补丁预检失败 ========\n'
        printf 'iproute2 版本: %s\n' "$version"
        printf '补丁文件: %s\n' "${patch_file#"$OPENWRT_DIR"/}"
        printf '%s\n' '---- patch 输出 ----'
        printf '%s\n' "$out"
      } >&2
      while IFS= read -r -d '' rej_file; do
        printf '%s\n' "---- 拒绝块: ${rej_file#"$ip_src"/} ----" >&2
        sed -n '1,60p' "$rej_file" >&2
      done < <(find "$ip_src" -name '*.rej' -print0)
      die "iproute2 补丁预检失败：${patch_file#"$OPENWRT_DIR"/}（iproute2 $version）"
    fi
    count=$((count + 1))
  done
  log "iproute2 $version 补丁预检通过：共 $count 个"
}

check_iproute2_patches

log "内核 $full_version 补丁兼容性预检通过：共 $applied 个补丁（耗时 ${SECONDS}s）"

if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
  {
    printf '## 内核补丁兼容性预检\n\n'
    printf '| 项目 | 值 |\n'
    printf '| --- | --- |\n'
    printf '| 内核版本 | %s |\n' "$full_version"
    printf '| 源码包 SHA256 | %s |\n' "${expected_hash:-未提供}"
    printf '| 应用补丁数 | %s |\n' "$applied"
    printf '| BBRv3 | %s |\n' "$BBRV3_ENABLED"
  } >> "$GITHUB_STEP_SUMMARY"
fi
