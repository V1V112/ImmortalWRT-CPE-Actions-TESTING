#!/usr/bin/env bash

# OpenWrt 源码树补丁清单工具，供 stage-*.sh 在 source common.sh 之后引用。
#
# 清单格式（每行一个条目，TAB 分隔）：
#   copy<TAB><目标文件>
#   openwrt-patch<TAB><源补丁><TAB><补丁副本>
#
# 应用补丁时会把补丁内容复制到 `<manifest>.store/`，这样即使仓库里的补丁
# 之后被删除或改写，也能按当初应用的内容安全撤销。

patch_manifest_add() {
  local manifest="$1"
  local kind="$2"
  local value="$3"

  printf '%s\t%s\n' "$kind" "$value" >> "$manifest"
}

patch_manifest_reverse() {
  local openwrt_dir="$1"
  local patch_file="$2"
  local project_dir="$3"
  local display_path="$4"

  if [ ! -f "$patch_file" ]; then
    warn "补丁内容已丢失，无法撤销：${display_path#"$project_dir"/}"
    return 0
  fi
  if ! patch -R -p1 --batch --dry-run -d "$openwrt_dir" < "$patch_file" >/dev/null 2>&1; then
    warn "补丁未处于已应用状态，跳过撤销：${display_path#"$project_dir"/}"
    return 0
  fi
  if patch -R -p1 --batch -d "$openwrt_dir" < "$patch_file" >/dev/null 2>&1; then
    log "已撤销源码树补丁：${display_path#"$project_dir"/}"
  else
    warn "撤销源码树补丁失败（可能已被手动修改）：${display_path#"$project_dir"/}"
  fi
}

patch_manifest_cleanup() {
  local openwrt_dir="$1"
  local manifest="$2"
  local project_dir="$3"
  local kind target store patch_file index
  local -a kinds=()
  local -a targets=()
  local -a stores=()

  [ -f "$manifest" ] || return 0

  while IFS=$'\t' read -r kind target store; do
    [ -n "$kind" ] || continue
    kinds+=("$kind")
    targets+=("$target")
    stores+=("$store")
  done < "$manifest"

  if [ "${#kinds[@]}" -gt 0 ]; then
    for ((index = ${#kinds[@]} - 1; index >= 0; index--)); do
      kind="${kinds[index]}"
      target="${targets[index]}"
      store="${stores[index]}"
      case "$kind" in
        copy)
          if [ -f "$target" ]; then
            rm -f "$target"
            log "已移除已放置的补丁：${target#"$openwrt_dir"/}"
          fi
          ;;
        openwrt-patch)
          patch_file="$store"
          if [ -z "$patch_file" ] || [ ! -f "$patch_file" ]; then
            patch_file="$target"
          fi
          patch_manifest_reverse "$openwrt_dir" "$patch_file" "$project_dir" "$target"
          ;;
        *)
          warn "忽略未知的补丁清单记录：$kind"
          ;;
      esac
    done
  fi

  rm -f "$manifest"
  rm -rf "$manifest.store"
}

patch_manifest_apply() {
  local openwrt_dir="$1"
  local patch_file="$2"
  local manifest="$3"
  local label="$4"
  local out store_dir store_file

  need_file "$patch_file"
  store_dir="$manifest.store"
  mkdir -p "$store_dir"
  store_file="$store_dir/$(sha256_of "$patch_file").patch"
  cp "$patch_file" "$store_file"

  if out="$(patch -p1 --batch --forward --dry-run -d "$openwrt_dir" < "$patch_file" 2>&1)"; then
    patch -p1 --batch --forward -d "$openwrt_dir" < "$patch_file" >/dev/null
    log "已应用补丁（$label）：${patch_file##*/}"
  elif patch -R -p1 --batch --dry-run -d "$openwrt_dir" < "$patch_file" >/dev/null 2>&1; then
    log "补丁已应用（$label）：${patch_file##*/}"
  else
    printf '%s\n' "$out" >&2
    die "无法应用补丁（$label）：$patch_file"
  fi

  printf 'openwrt-patch\t%s\t%s\n' "$patch_file" "$store_file" >> "$manifest"
}
