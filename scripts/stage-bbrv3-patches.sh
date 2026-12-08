#!/usr/bin/env bash

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/common.sh
source "$SCRIPT_DIR/common.sh"

usage() {
  printf '用法: %s [--enable|--disable] <openwrt-dir>\n' "$0"
}

ENABLED="${BBRV3_ENABLED:-true}"
while [ "$#" -gt 0 ]; do
  case "$1" in
    --disable) ENABLED=false ;;
    --enable) ENABLED=true ;;
    -h|--help) usage; exit 0 ;;
    --) shift; break ;;
    -*) die "未知选项: $1" ;;
    *) break ;;
  esac
  shift
done

OPENWRT_DIR="${1:-${OPENWRT_DIR:-}}"
if [ -z "$OPENWRT_DIR" ]; then
  usage
  die "缺少 ImmortalWrt 源码目录"
fi
need_dir "$OPENWRT_DIR"

case "$ENABLED" in
  true|1|yes) ENABLED=true ;;
  false|0|no) ENABLED=false ;;
  *) die "BBRV3_ENABLED 只接受 true 或 false：$ENABLED" ;;
esac

PROJECT_DIR="${PROJECT_DIR:-$(project_dir)}"
BBRV3_PATCH_ROOT="${BBRV3_PATCH_ROOT:-$PROJECT_DIR/patches/common/bbrv3}"
MANIFEST="$OPENWRT_DIR/.bbrv3-manifest"
GENERIC_DIR="$OPENWRT_DIR/target/linux/generic"
IPROUTE2_PATCH_DIR="$OPENWRT_DIR/package/network/utils/iproute2/patches"
export LC_ALL=C

kernel_patchver="$(rockchip_kernel_patchver "$OPENWRT_DIR")"

remove_staged_files() {
  local kind target

  [ -f "$MANIFEST" ] || return 0
  while IFS=$'\t' read -r kind target; do
    [ -n "$kind" ] || continue
    case "$kind" in
      copy)
        if [ -f "$target" ]; then
          rm -f "$target"
          log "已移除旧的 BBRv3 补丁：${target#"$OPENWRT_DIR"/}"
        fi
        ;;
      openwrt-patch)
        if [ -f "$target" ]; then
          if patch -R -p1 --batch --dry-run -d "$OPENWRT_DIR" < "$target" >/dev/null 2>&1; then
            if patch -R -p1 --batch -d "$OPENWRT_DIR" < "$target" >/dev/null 2>&1; then
              log "已撤销源码树补丁：${target#"$PROJECT_DIR"/}"
            else
              warn "撤销源码树补丁失败（可能已被手动修改）：${target#"$PROJECT_DIR"/}"
            fi
          else
            warn "无法撤销源码树补丁（可能已被手动修改）：${target#"$PROJECT_DIR"/}"
          fi
        fi
        ;;
      *)
        warn "忽略未知的 BBRv3 状态记录：$kind"
        ;;
    esac
  done < "$MANIFEST"
  rm -f "$MANIFEST"
}

remove_legacy_patches() {
  local dir="$GENERIC_DIR/backport-$kernel_patchver"
  local legacy

  [ -d "$dir" ] || return 0
  for legacy in "$dir"/010-bbr3-*.patch; do
    [ -f "$legacy" ] || continue
    rm -f "$legacy"
    warn "已移除旧版 BBRv3 补丁：${legacy#"$OPENWRT_DIR"/}"
  done
}

record_copy() {
  printf 'copy\t%s\n' "$1" >> "$MANIFEST"
}

deploy_copy_dir() {
  local src="$1"
  local dst="$2"
  local label="$3"
  local patch_file dst_file count=0
  local -a patches=()

  [ -d "$src" ] || return 0
  for patch_file in "$src"/*.patch; do
    [ -f "$patch_file" ] || continue
    patches+=("$patch_file")
  done
  if [ "${#patches[@]}" -eq 0 ]; then
    die "在 ${src#"$PROJECT_DIR"/} 中没有找到 $label 补丁"
  fi

  need_dir "$dst"
  for patch_file in "${patches[@]}"; do
    dst_file="$dst/${patch_file##*/}"
    if [ -f "$dst_file" ] && ! cmp -s "$patch_file" "$dst_file"; then
      die "目标位置已有不同内容的同名补丁：$dst_file；请先清理后重试"
    fi
    if [ -f "$dst_file" ]; then
      log "$label 补丁已就位：${dst_file#"$OPENWRT_DIR"/}"
    else
      cp "$patch_file" "$dst_file"
      log "已放置 $label 补丁：${dst_file#"$OPENWRT_DIR"/}"
    fi
    record_copy "$dst_file"
    count=$((count + 1))
  done
  log "内核 $kernel_patchver 的 $label 补丁共 $count 个"
}

apply_tree_patch() {
  local src="$1"
  local out

  need_file "$src"
  if out="$(patch -p1 --batch --forward --dry-run -d "$OPENWRT_DIR" < "$src" 2>&1)"; then
    patch -p1 --batch --forward -d "$OPENWRT_DIR" < "$src" >/dev/null
    log "已应用源码树补丁：${src#"$PROJECT_DIR"/}"
  elif patch -R -p1 --batch --dry-run -d "$OPENWRT_DIR" < "$src" >/dev/null 2>&1; then
    log "源码树补丁已应用：${src##*/}"
  else
    printf '%s\n' "$out" >&2
    die "无法应用 BBRv3 源码树补丁：${src#"$PROJECT_DIR"/}"
  fi
  printf 'openwrt-patch\t%s\n' "$src" >> "$MANIFEST"
}

remove_staged_files
remove_legacy_patches

if [ "$ENABLED" != true ]; then
  log "已禁用 BBRv3：使用 ImmortalWrt 原生 BBR，未放置任何自定义补丁"
  exit 0
fi

src="$BBRV3_PATCH_ROOT/kernel-$kernel_patchver"
if [ ! -d "$src" ]; then
  available=""
  if [ -d "$BBRV3_PATCH_ROOT" ]; then
    for patch_dir in "$BBRV3_PATCH_ROOT"/kernel-*; do
      [ -d "$patch_dir" ] || continue
      version="${patch_dir##*/kernel-}"
      [ -n "$available" ] && available="$available, "
      available="$available$version"
    done
  fi
  [ -n "$available" ] || available="无"
  die "在 ${BBRV3_PATCH_ROOT#"$PROJECT_DIR"/} 下没有适用于内核 $kernel_patchver 的本地 BBRv3 补丁集。可用内核版本: $available"
fi

if [ ! -d "$src/hack" ] && [ ! -d "$src/backport" ] && [ ! -d "$src/bbr3" ]; then
  die "内核 $kernel_patchver 的 BBRv3 补丁集缺少 hack/ 或 backport/ 目录：${src#"$PROJECT_DIR"/}"
fi

: > "$MANIFEST"

if [ -d "$src/hack" ]; then
  deploy_copy_dir "$src/hack" "$GENERIC_DIR/hack-$kernel_patchver" "hack"
fi
if [ -d "$src/backport" ]; then
  deploy_copy_dir "$src/backport" "$GENERIC_DIR/backport-$kernel_patchver" "backport"
elif [ -d "$src/bbr3" ]; then
  deploy_copy_dir "$src/bbr3" "$GENERIC_DIR/backport-$kernel_patchver" "backport"
fi

if [ -d "$src/openwrt" ]; then
  for tree_patch in "$src/openwrt"/*.patch; do
    [ -f "$tree_patch" ] || continue
    apply_tree_patch "$tree_patch"
  done
fi

if [ -d "$BBRV3_PATCH_ROOT/iproute2" ]; then
  if [ -d "$IPROUTE2_PATCH_DIR" ]; then
    deploy_copy_dir "$BBRV3_PATCH_ROOT/iproute2" "$IPROUTE2_PATCH_DIR" "iproute2"
  else
    warn "未找到 iproute2 补丁目录，跳过 BBRv3 诊断补丁：${IPROUTE2_PATCH_DIR#"$OPENWRT_DIR"/}"
  fi
fi

log "BBRv3 补丁部署完成：内核 $kernel_patchver，清单 ${MANIFEST#"$OPENWRT_DIR"/}"

if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
  {
    printf '## BBRv3 补丁部署\n\n'
    printf '| 项目 | 值 |\n'
    printf '| --- | --- |\n'
    printf '| 内核版本 | %s |\n' "$kernel_patchver"
    printf '| 补丁集 | %s |\n' "${src#"$PROJECT_DIR"/}"
    printf '| 状态 | 已启用 |\n'
  } >> "$GITHUB_STEP_SUMMARY"
fi
