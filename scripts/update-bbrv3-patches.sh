#!/usr/bin/env bash

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/common.sh
source "$SCRIPT_DIR/common.sh"

usage() {
  cat <<'EOF'
用法: update-bbrv3-patches.sh [选项] <rk-action-commit>

从 RK-action 指定提交下载并更新 BBRv3 补丁：
  - 951-net-tcp-bbr3-support.patch（从 0010 外层补丁提取）
  - 500-ss-output-TCP-BBRv3-diag-information.patch（从 0011 外层补丁提取）
  - config-6.18-bbr1.patch（0016，原样保存）
并重写 patches/common/bbrv3/provenance.tsv，最后运行 BBRv3 校验测试。

选项:
  --from-dir DIR   使用已下载的 0010/0011/0016 补丁，不访问网络
  --openwrt DIR    更新后把补丁部署到指定 ImmortalWrt 源码树并运行内核预检
  --dry-run        只提取、校验并打印结果，不写入文件
  --no-test        跳过 tests/test-bbrv3-patches.sh（仅供离线测试使用）
  -h, --help       显示本帮助

环境变量:
  BBRV3_PATCH_ROOT   补丁根目录，默认 <project>/patches/common/bbrv3
  RK_ACTION_SUBDIR   上游补丁子目录，默认 openwrt-2512-618-rk-dev/mypatch-core-618/mypatch-bbr-v3
EOF
}

PROJECT_DIR="${PROJECT_DIR:-$(project_dir)}"
BBRV3_PATCH_ROOT="${BBRV3_PATCH_ROOT:-$PROJECT_DIR/patches/common/bbrv3}"
RK_ACTION_REPO="https://github.com/lunatickochiya/RK-action"
RK_ACTION_SUBDIR="${RK_ACTION_SUBDIR:-openwrt-2512-618-rk-dev/mypatch-core-618/mypatch-bbr-v3}"
BBR_OUTER_PATCH="0010-kernel-update-TCP-BBR-to-v3.patch"
IPROUTE2_OUTER_PATCH="0011-iproute2-ss-output-TCP-BBRv3-diag-information.patch"
CONFIG_OUTER_PATCH="0016-kernel-config-disable-tcp-cong-bbr1.patch"

from_dir=""
openwrt_dir=""
dry_run=false
run_tests=true

while [ "$#" -gt 0 ]; do
  case "$1" in
    --from-dir)
      [ "$#" -ge 2 ] || die "--from-dir 缺少目录参数"
      from_dir="$2"
      shift 2
      ;;
    --openwrt)
      [ "$#" -ge 2 ] || die "--openwrt 缺少目录参数"
      openwrt_dir="$2"
      shift 2
      ;;
    --dry-run)
      dry_run=true
      shift
      ;;
    --no-test)
      run_tests=false
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    --)
      shift
      break
      ;;
    -*)
      die "未知选项: $1"
      ;;
    *)
      break
      ;;
  esac
done

commit="${1:-}"
if [ -z "$commit" ]; then
  usage
  die "缺少 RK-action 提交 SHA"
fi
[ "$#" -eq 1 ] || die "只接受一个 RK-action 提交 SHA"
[ "${#commit}" -eq 40 ] || die "需要完整 40 位 commit SHA：$commit"
case "$commit" in
  *[!0-9a-f]*) die "commit SHA 只能包含小写十六进制字符：$commit" ;;
esac

if [ -n "$from_dir" ]; then
  need_dir "$from_dir"
fi
if [ -n "$openwrt_dir" ]; then
  need_dir "$openwrt_dir"
fi

workdir="$(mktemp -d "${TMPDIR:-/tmp}/bbrv3-update.XXXXXX")"
cleanup() {
  if [ -n "${provenance:-}" ]; then
    rm -f "$provenance.tmp"
  fi
  rm -rf "$workdir"
}
trap cleanup EXIT

target_bbr="$BBRV3_PATCH_ROOT/kernel-6.18/hack/951-net-tcp-bbr3-support.patch"
target_iproute2="$BBRV3_PATCH_ROOT/iproute2/500-ss-output-TCP-BBRv3-diag-information.patch"
target_config="$BBRV3_PATCH_ROOT/kernel-6.18/openwrt/config-6.18-bbr1.patch"
provenance="$BBRV3_PATCH_ROOT/provenance.tsv"

unless_changed() {
  local new_file="$1"
  local old_file="$2"
  local label="$3"

  if [ -f "$old_file" ] && cmp -s "$new_file" "$old_file"; then
    log "$label 未变化"
  else
    log "$label 有更新"
  fi
}

fetch_outer_patches() {
  local name

  for name in "$BBR_OUTER_PATCH" "$IPROUTE2_OUTER_PATCH" "$CONFIG_OUTER_PATCH"; do
    if [ -n "$from_dir" ]; then
      need_file "$from_dir/$name"
      cp "$from_dir/$name" "$workdir/$name"
    else
      if command -v curl >/dev/null 2>&1; then
        curl -fsSL --retry 3 --connect-timeout 20 \
          -o "$workdir/$name" "$RK_ACTION_REPO/raw/$commit/$RK_ACTION_SUBDIR/$name" ||
          die "下载失败: $RK_ACTION_REPO/$commit/$RK_ACTION_SUBDIR/$name"
      elif command -v wget >/dev/null 2>&1; then
        wget -O "$workdir/$name" "$RK_ACTION_REPO/raw/$commit/$RK_ACTION_SUBDIR/$name" ||
          die "下载失败: $RK_ACTION_REPO/$commit/$RK_ACTION_SUBDIR/$name"
      else
        die "缺少 curl/wget，无法下载上游补丁"
      fi
    fi
  done
}

prepare_outer_tree() {
  local patch_file="$1"
  local dest="$2"
  local path

  mkdir -p "$dest"
  while IFS= read -r path; do
    [ -n "$path" ] || continue
    mkdir -p "$dest/$(dirname "$path")"
  done < <(awk '/^\+\+\+ b\// { sub(/^\+\+\+ b\//, ""); print }' "$patch_file")
  patch -p1 -f -d "$dest" < "$patch_file" >/dev/null ||
    die "无法应用外层补丁：${patch_file##*/}"
}

find_one_file() {
  local dest="$1"
  local pattern="$2"
  local found

  found="$(find "$dest" -type f -name "$pattern" -print -quit)"
  [ -n "$found" ] || return 1
  printf '%s\n' "$found"
}

validate_bbr_patch() {
  local file="$1"

  if ! awk '
    /rcv_collapse_credit[[:space:]]*=[[:space:]]*0;/ { seen = 1 }
    seen && /^\+[[:space:]]*tp->fast_ack_mode[[:space:]]*=[[:space:]]*0;/ { found = 1 }
    END { exit(found ? 0 : 1) }
  ' "$file"; then
    die "951 补丁未在 rcv_collapse_credit 之后复位 fast_ack_mode"
  fi
  grep -Eq '^\+#define[[:space:]]+BBR_VERSION[[:space:]]+3$' "$file" ||
    die "951 补丁缺少 BBR_VERSION 3"
  grep -Eq '^\+obj-\$\(CONFIG_TCP_CONG_BBR1\) \+= tcp_bbr1\.o$' "$file" ||
    die "951 补丁缺少 tcp_bbr1 构建规则"
  grep -Fxq '+config TCP_CONG_BBR1' "$file" ||
    die "951 补丁缺少 TCP_CONG_BBR1 Kconfig"
}

validate_iproute2_patch() {
  local file="$1"

  grep -Fq 'misc/ss.c' "$file" || die "iproute2 补丁未修改 misc/ss.c"
  grep -Fq 'bbr_extra_acked' "$file" || die "iproute2 补丁缺少 BBRv3 字段"
}

validate_config_patch() {
  local file="$1"

  grep -Fq 'target/linux/generic/config-6.18' "$file" ||
    die "0016 补丁的目标不再是 config-6.18，请确认是否需要新增内核版本目录"
  grep -Fxq '+# CONFIG_TCP_CONG_BBR1 is not set' "$file" ||
    die "0016 补丁未禁用 CONFIG_TCP_CONG_BBR1"
}

mkdir -p "$workdir/951" "$workdir/iproute2"
fetch_outer_patches
prepare_outer_tree "$workdir/$BBR_OUTER_PATCH" "$workdir/951"
prepare_outer_tree "$workdir/$IPROUTE2_OUTER_PATCH" "$workdir/iproute2"

bbr_source="$(find_one_file "$workdir/951" '951-*.patch')" ||
  die "0010 外层补丁中没有找到 951-*.patch"
iproute2_source="$(find_one_file "$workdir/iproute2" '500-*.patch')" ||
  die "0011 外层补丁中没有找到 500-*.patch"
bbr_rel="${bbr_source#"$workdir/951/"}"
iproute2_rel="${iproute2_source#"$workdir/iproute2/"}"

case "$bbr_rel" in
  target/linux/generic/hack-6.18/951-*.patch) ;;
  *)
    die "上游 951 补丁路径变为 $bbr_rel，请先确认本地 kernel-6.18 目录是否需要调整"
    ;;
esac
case "$iproute2_rel" in
  package/network/utils/iproute2/patches/500-*.patch) ;;
  *)
    die "上游 iproute2 补丁路径变为 $iproute2_rel，请先确认部署路径"
    ;;
esac

validate_bbr_patch "$bbr_source"
validate_iproute2_patch "$iproute2_source"
validate_config_patch "$workdir/$CONFIG_OUTER_PATCH"

bbr_sha="$(sha256_of "$bbr_source")"
iproute2_sha="$(sha256_of "$iproute2_source")"
config_sha="$(sha256_of "$workdir/$CONFIG_OUTER_PATCH")"
outer_bbr_sha="$(sha256_of "$workdir/$BBR_OUTER_PATCH")"
outer_iproute2_sha="$(sha256_of "$workdir/$IPROUTE2_OUTER_PATCH")"
outer_config_sha="$(sha256_of "$workdir/$CONFIG_OUTER_PATCH")"

unless_changed "$bbr_source" "$target_bbr" "951 补丁"
unless_changed "$iproute2_source" "$target_iproute2" "iproute2 诊断补丁"
unless_changed "$workdir/$CONFIG_OUTER_PATCH" "$target_config" "BBR1 配置补丁"

if [ "$dry_run" = true ]; then
  log "dry-run：未写入文件"
  log "  RK-action: $commit"
  log "  951 SHA256: $bbr_sha（外层 0010: $outer_bbr_sha）"
  log "  iproute2 SHA256: $iproute2_sha（外层 0011: $outer_iproute2_sha）"
  log "  config SHA256: $config_sha（外层 0016: $outer_config_sha）"
  exit 0
fi

backup_dir="$workdir/backup"
mkdir -p "$backup_dir"
for pair in "bbr:$target_bbr" "iproute2:$target_iproute2" "config:$target_config" "provenance:$provenance"; do
  name="${pair%%:*}"
  file="${pair#*:}"
  if [ -f "$file" ]; then
    cp "$file" "$backup_dir/$name"
  else
    : > "$backup_dir/$name.missing"
  fi
done

restore_file() {
  local name="$1"
  local file="$2"

  if [ -f "$backup_dir/$name" ]; then
    cp "$backup_dir/$name" "$file"
  else
    rm -f "$file"
  fi
}

restore_all() {
  restore_file bbr "$target_bbr"
  restore_file iproute2 "$target_iproute2"
  restore_file config "$target_config"
  restore_file provenance "$provenance"
}

mkdir -p "$(dirname "$target_bbr")" "$(dirname "$target_iproute2")" "$(dirname "$target_config")"
cp "$bbr_source" "$target_bbr"
cp "$iproute2_source" "$target_iproute2"
cp "$workdir/$CONFIG_OUTER_PATCH" "$target_config"
chmod 644 "$target_bbr" "$target_iproute2" "$target_config"

{
  printf '# BBRv3 内核补丁来源清单\n'
  printf '# 基准目录：patches/common/bbrv3/\n'
  printf '# 字段：相对路径<TAB>上游仓库<TAB>上游 Commit<TAB>上游原始路径<TAB>SHA256\n'
  printf '# 由 scripts/update-bbrv3-patches.sh 生成；外层补丁 SHA256 0010=%s 0011=%s 0016=%s\n' \
    "$outer_bbr_sha" "$outer_iproute2_sha" "$outer_config_sha"
  printf 'kernel-6.18/hack/951-net-tcp-bbr3-support.patch\t%s\t%s\t%s\t%s\n' \
    "$RK_ACTION_REPO" "$commit" "$RK_ACTION_SUBDIR/$BBR_OUTER_PATCH" "$bbr_sha"
  printf 'kernel-6.18/openwrt/config-6.18-bbr1.patch\t%s\t%s\t%s\t%s\n' \
    "$RK_ACTION_REPO" "$commit" "$RK_ACTION_SUBDIR/$CONFIG_OUTER_PATCH" "$config_sha"
  printf 'iproute2/500-ss-output-TCP-BBRv3-diag-information.patch\t%s\t%s\t%s\t%s\n' \
    "$RK_ACTION_REPO" "$commit" "$RK_ACTION_SUBDIR/$IPROUTE2_OUTER_PATCH" "$iproute2_sha"
} > "$provenance.tmp"
mv "$provenance.tmp" "$provenance"
chmod 644 "$provenance"

if [ "$run_tests" = true ]; then
  if ! bash "$PROJECT_DIR/tests/test-bbrv3-patches.sh"; then
    restore_all
    die "更新后 BBRv3 校验失败，已恢复更新前的补丁"
  fi
fi

if [ -n "$openwrt_dir" ]; then
  bash "$PROJECT_DIR/scripts/stage-bbrv3-patches.sh" "$openwrt_dir"
  BBRV3_ENABLED=true bash "$PROJECT_DIR/scripts/check-kernel-patches.sh" "$openwrt_dir"
fi

log "BBRv3 补丁已更新到 RK-action $commit"
log "  951 SHA256: $bbr_sha"
log "  iproute2 SHA256: $iproute2_sha"
log "  config SHA256: $config_sha"
log "  provenance: ${provenance#"$PROJECT_DIR"/}"
