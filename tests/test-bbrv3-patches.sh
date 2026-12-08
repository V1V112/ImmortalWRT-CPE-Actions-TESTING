#!/usr/bin/env bash

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
# shellcheck source=scripts/common.sh
source "$PROJECT_DIR/scripts/common.sh"

bbr_root="$PROJECT_DIR/patches/common/bbrv3"
provenance="$bbr_root/provenance.tsv"
bbrv3_patch="$bbr_root/kernel-6.18/hack/951-net-tcp-bbr3-support.patch"
bbr1_config_patch="$bbr_root/kernel-6.18/openwrt/config-6.18-bbr1.patch"
iproute2_patch="$bbr_root/iproute2/500-ss-output-TCP-BBRv3-diag-information.patch"

need_file "$provenance"
need_file "$bbrv3_patch"
need_file "$bbr1_config_patch"
need_file "$iproute2_patch"

if [ -d "$bbr_root/kernel-6.18/bbr3" ]; then
  die "旧的 kernel-6.18/bbr3 补丁目录仍然存在"
fi

entries=0
while IFS=$'\t' read -r rel_path repo commit upstream_path expected_sha extra; do
  case "$rel_path" in
    ''|'#'*) continue ;;
  esac
  if [ -z "$repo" ] || [ -z "$commit" ] || [ -z "$upstream_path" ] || [ -z "$expected_sha" ] || [ -n "$extra" ]; then
    die "provenance.tsv 行格式错误: $rel_path"
  fi
  [ "${#commit}" -eq 40 ] || die "provenance.tsv 中的 Commit 不是完整 SHA: $commit"
  case "$commit" in
    *[!0-9a-f]*) die "provenance.tsv 中的 Commit 含非法字符: $commit" ;;
  esac
  need_file "$bbr_root/$rel_path"
  actual_sha="$(sha256_of "$bbr_root/$rel_path")"
  if [ "$actual_sha" != "$expected_sha" ]; then
    die "补丁 SHA256 与 provenance.tsv 不符: $rel_path（期望 $expected_sha，实际 $actual_sha）"
  fi
  entries=$((entries + 1))
done < "$provenance"
[ "$entries" -ge 3 ] || die "provenance.tsv 记录数量异常: $entries"

# 6.18.66 回归点：tcp_disconnect() 先复位 rcv_collapse_credit，再复位 fast_ack_mode。
if ! awk '
  /rcv_collapse_credit[[:space:]]*=[[:space:]]*0;/ { seen = 1 }
  seen && /^\+[[:space:]]*tp->fast_ack_mode[[:space:]]*=[[:space:]]*0;/ { found = 1 }
  END { exit(found ? 0 : 1) }
' "$bbrv3_patch"; then
  die "951 补丁未在 rcv_collapse_credit 之后复位 fast_ack_mode"
fi
grep -Eq '^\+#define[[:space:]]+BBR_VERSION[[:space:]]+3$' "$bbrv3_patch" ||
  die "951 补丁缺少 BBR_VERSION 3"
grep -Eq '^\+obj-\$\(CONFIG_TCP_CONG_BBR1\) \+= tcp_bbr1\.o$' "$bbrv3_patch" ||
  die "951 补丁缺少 tcp_bbr1 构建规则"
grep -Fxq '+config TCP_CONG_BBR1' "$bbrv3_patch" ||
  die "951 补丁缺少 TCP_CONG_BBR1 Kconfig"

grep -Fxq '+# CONFIG_TCP_CONG_BBR1 is not set' "$bbr1_config_patch" ||
  die "BBR1 配置补丁内容不正确"

grep -Fq 'misc/ss.c' "$iproute2_patch" ||
  die "iproute2 诊断补丁未修改 misc/ss.c"
grep -Fq 'bbr_extra_acked' "$iproute2_patch" ||
  die "iproute2 诊断补丁缺少 BBRv3 字段"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

# validate-build.sh bbr 需要能识别启用的 BBRv3 与残留的自定义 BBR。
bbr_build="$tmp/bbr-build"
bbr_linux="$bbr_build/build_dir/target-aarch64_cpu/linux-rockchip_armv8/linux-6.18.66"
mkdir -p "$bbr_linux/net/ipv4"
printf '#define BBR_VERSION\t\t3\n' > "$bbr_linux/net/ipv4/tcp_bbr.c"
: > "$bbr_linux/net/ipv4/tcp_bbr.ko"
printf 'CONFIG_TCP_CONG_BBR=m\n# CONFIG_TCP_CONG_BBR1 is not set\n' > "$bbr_linux/.config"
BBRV3_ENABLED=true bash "$PROJECT_DIR/scripts/validate-build.sh" bbr "$bbr_build" m28c > /dev/null

sed -i.bak 's/^# CONFIG_TCP_CONG_BBR1 is not set$/CONFIG_TCP_CONG_BBR1=m/' \
  "$bbr_linux/.config"
if BBRV3_ENABLED=true bash "$PROJECT_DIR/scripts/validate-build.sh" bbr "$bbr_build" m28c > /dev/null 2>&1; then
  die "启用 BBRv3 时 CONFIG_TCP_CONG_BBR1=m 应校验失败"
fi

# 禁用 BBRv3 时不应保留 BBR_VERSION 或 tcp_bbr1.ko。
printf 'CONFIG_TCP_CONG_BBR=m\n' > "$bbr_linux/.config"
: > "$bbr_linux/net/ipv4/tcp_bbr1.ko"
if BBRV3_ENABLED=false bash "$PROJECT_DIR/scripts/validate-build.sh" bbr "$bbr_build" m28c > /dev/null 2>&1; then
  die "禁用 BBRv3 时残留 tcp_bbr1.ko 应校验失败"
fi
rm -f "$bbr_linux/net/ipv4/tcp_bbr1.ko" "$bbr_linux/net/ipv4/tcp_bbr.c"
printf '/* stock bbr v1 */\n' > "$bbr_linux/net/ipv4/tcp_bbr.c"
BBRV3_ENABLED=false bash "$PROJECT_DIR/scripts/validate-build.sh" bbr "$bbr_build" m28c > /dev/null

# 无匹配补丁集时必须提前失败，并给出可用版本列表。
unsupported="$tmp/unsupported"
mkdir -p "$unsupported/target/linux/rockchip"
printf 'KERNEL_PATCHVER:=6.19\n' > "$unsupported/target/linux/rockchip/Makefile"
if bash "$PROJECT_DIR/scripts/stage-bbrv3-patches.sh" "$unsupported" > "$tmp/unsupported.log" 2>&1; then
  die "缺少 6.19 补丁集时不应成功"
fi
grep -Fq '没有适用于内核 6.19' "$tmp/unsupported.log" ||
  die "缺少补丁集时的错误信息不清晰"

if BBRV3_ENABLED=maybe bash "$PROJECT_DIR/scripts/stage-bbrv3-patches.sh" "$unsupported" > "$tmp/invalid.log" 2>&1; then
  die "非法 BBRV3_ENABLED 值不应成功"
fi
grep -Fq 'BBRV3_ENABLED 只接受 true 或 false' "$tmp/invalid.log" ||
  die "非法 BBRV3_ENABLED 的错误信息不清晰"

# 更新脚本：用合成的外层补丁验证提取、校验、provenance 写入和失败回滚。
updater="$PROJECT_DIR/scripts/update-bbrv3-patches.sh"
upstream="$tmp/upstream"
mkdir -p "$upstream"

make_new_file_patch() {
  local target_path="$1"
  local source_file="$2"
  local output="$3"
  local count

  count="$(wc -l < "$source_file" | tr -d '[:space:]')"
  {
    printf 'diff --git a/%s b/%s\n' "$target_path" "$target_path"
    printf 'new file mode 100644\n'
    printf -- '--- /dev/null\n'
    printf '+++ b/%s\n' "$target_path"
    printf '@@ -0,0 +1,%s @@\n' "$count"
    sed 's/^/+/' "$source_file"
  } > "$output"
}

fake_commit=0123456789abcdef0123456789abcdef01234567
bbr_outer_name=0010-kernel-update-TCP-BBR-to-v3.patch
iproute2_outer_name=0011-iproute2-ss-output-TCP-BBRv3-diag-information.patch
config_outer_name=0016-kernel-config-disable-tcp-cong-bbr1.patch

cat > "$tmp/951-src" <<'PATCH'
From: test
 	tp->rcv_collapse_credit = 0;
+	tp->fast_ack_mode = 0;
+#define BBR_VERSION		3
+obj-$(CONFIG_TCP_CONG_BBR1) += tcp_bbr1.o
+config TCP_CONG_BBR1
PATCH

cat > "$tmp/500-src" <<'PATCH'
From: test
--- a/misc/ss.c
+++ b/misc/ss.c
@@ -1 +1 @@
-	x
+	bbr_extra_acked
PATCH

cat > "$tmp/config-src" <<'PATCH'
From: test
--- a/target/linux/generic/config-6.18
+++ b/target/linux/generic/config-6.18
@@ -1 +1,2 @@
 # CONFIG_TCP_CONG_BBR is not set
+# CONFIG_TCP_CONG_BBR1 is not set
PATCH

make_new_file_patch "target/linux/generic/hack-6.18/951-net-tcp-bbr3-support.patch" \
  "$tmp/951-src" "$upstream/$bbr_outer_name"
make_new_file_patch "package/network/utils/iproute2/patches/500-ss-output-TCP-BBRv3-diag-information.patch" \
  "$tmp/500-src" "$upstream/$iproute2_outer_name"
cp "$tmp/config-src" "$upstream/$config_outer_name"

hash_tree() {
  local root="$1"
  local file

  while IFS= read -r file; do
    printf '%s  %s\n' "$(sha256_of "$file")" "${file#"$root"/}"
  done < <(find "$root" -type f | LC_ALL=C sort)
}

updater_root="$tmp/updater-root"
cp -R "$PROJECT_DIR/patches/common/bbrv3" "$updater_root"

before="$(hash_tree "$updater_root")"
BBRV3_PATCH_ROOT="$updater_root" bash "$updater" --from-dir "$upstream" --dry-run "$fake_commit" > /dev/null
[ "$before" = "$(hash_tree "$updater_root")" ] || die "更新脚本 dry-run 不应写入文件"

BBRV3_PATCH_ROOT="$updater_root" bash "$updater" --from-dir "$upstream" --no-test "$fake_commit" > /dev/null
cmp "$tmp/951-src" "$updater_root/kernel-6.18/hack/951-net-tcp-bbr3-support.patch" ||
  die "更新脚本未写入 951 补丁"
cmp "$tmp/500-src" "$updater_root/iproute2/500-ss-output-TCP-BBRv3-diag-information.patch" ||
  die "更新脚本未写入 iproute2 补丁"
cmp "$tmp/config-src" "$updater_root/kernel-6.18/openwrt/config-6.18-bbr1.patch" ||
  die "更新脚本未写入 BBR1 配置补丁"
grep -Fq "$fake_commit" "$updater_root/provenance.tsv" ||
  die "更新脚本未把新 Commit 写入 provenance"
grep -Fq "$(sha256_of "$tmp/951-src")" "$updater_root/provenance.tsv" ||
  die "更新脚本未把新 SHA256 写入 provenance"

if BBRV3_PATCH_ROOT="$updater_root" bash "$updater" --from-dir "$upstream" --no-test abc > /dev/null 2>&1; then
  die "更新脚本应拒绝非完整 Commit"
fi

bad_upstream="$tmp/bad-upstream"
mkdir -p "$bad_upstream"
printf 'From: broken\n' > "$tmp/bad-951-src"
make_new_file_patch "target/linux/generic/hack-6.18/951-net-tcp-bbr3-support.patch" \
  "$tmp/bad-951-src" "$bad_upstream/$bbr_outer_name"
cp "$upstream/$iproute2_outer_name" "$bad_upstream/"
cp "$upstream/$config_outer_name" "$bad_upstream/"

broken_root="$tmp/broken-root"
cp -R "$PROJECT_DIR/patches/common/bbrv3" "$broken_root"
broken_before="$(hash_tree "$broken_root")"
if BBRV3_PATCH_ROOT="$broken_root" bash "$updater" --from-dir "$bad_upstream" --no-test "$fake_commit" > /dev/null 2>&1; then
  die "损坏的 951 补丁不应更新成功"
fi
[ "$broken_before" = "$(hash_tree "$broken_root")" ] ||
  die "更新失败后不应留下半更新的补丁"

log "BBRv3 补丁来源与内容校验通过（$entries 个文件；更新脚本已验证）"
