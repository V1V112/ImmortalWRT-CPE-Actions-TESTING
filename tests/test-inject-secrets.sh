#!/usr/bin/env bash

set -euo pipefail

if [ -z "${LC_ALL:-}" ] && command -v locale >/dev/null 2>&1; then
  if locale -a 2>/dev/null | grep -qi '^C\.UTF-8$'; then
    export LANG=C.UTF-8
    export LC_ALL=C.UTF-8
  elif locale -a 2>/dev/null | grep -qi '^C\.utf8$'; then
    export LANG=C.utf8
    export LC_ALL=C.utf8
  fi
fi

SCRIPT_ROOT_HINT="$(dirname "${BASH_SOURCE[0]}")/.."
if ROOT_DIR="$(git -C "$SCRIPT_ROOT_HINT" rev-parse --show-toplevel 2>/dev/null)"; then
  :
else
  ROOT_DIR="$(cd "$SCRIPT_ROOT_HINT" && pwd)"
fi

TMP_ROOT="$(mktemp -d)"
trap 'rm -rf "$TMP_ROOT"' EXIT

TOKEN='cf-token-for-test-0123456789abcdef'
PLACEHOLDER='填写 CloudFlare API Token令牌'

fail() {
  printf '失败：%s\n' "$*" >&2
  exit 1
}

pass() {
  printf '通过：%s\n' "$*"
}

assert_file() {
  [ -f "$1" ] || fail "预期文件不存在：$1"
}

assert_contains() {
  local file="$1"
  local expected="$2"

  grep -Fq -- "$expected" "$file" || fail "预期在 $file 中找到：$expected"
}

assert_not_contains() {
  local file="$1"
  local unexpected="$2"

  if grep -Fq -- "$unexpected" "$file"; then
    fail "不应在 $file 中找到：$unexpected"
  fi
}

assert_count() {
  local file="$1"
  local needle="$2"
  local expected="$3"
  local actual

  actual="$(grep -F -o -- "$needle" "$file" | wc -l | tr -d '[:space:]')"
  [ "$actual" = "$expected" ] || fail "预期 $file 中 $needle 出现 $expected 次，实际 $actual 次"
}

file_mode() {
  if stat -c '%a' "$1" >/dev/null 2>&1; then
    stat -c '%a' "$1"
  else
    stat -f '%Lp' "$1"
  fi
}

new_case() {
  local name="$1"

  CASE_DIR="$TMP_ROOT/$name"
  CASE_PROJECT_DIR="$CASE_DIR/project"
  CASE_OPENWRT_DIR="$CASE_DIR/openwrt"
  CASE_LOG="$CASE_DIR/run.log"
  CASE_DDNS="$CASE_OPENWRT_DIR/files/etc/config/ddns"

  mkdir -p "$CASE_PROJECT_DIR/configs" "$CASE_OPENWRT_DIR/files/etc/config"
  cp "$ROOT_DIR/configs/build-secrets.conf" "$CASE_PROJECT_DIR/configs/build-secrets.conf"
}

write_ddns() {
  cat > "$CASE_DDNS" <<EOF
config service 'cpe_ipv6'
	option enabled '1'
	option service_name 'cloudflare.com-v4'
	option lookup_host 'cpe.sharedrive.top'
	option password '$PLACEHOLDER'
	option param_opt 'zone_id=test-zone'
EOF
  chmod 0644 "$CASE_DDNS"
}

run_inject() {
  local required="$1"
  local token="$2"
  local actions="${3:-}"

  PROJECT_DIR="$CASE_PROJECT_DIR" \
    BUILD_SECRETS_REQUIRED="$required" \
    GITHUB_ACTIONS="$actions" \
    DDNS_CF_API_TOKEN="$token" \
    bash "$ROOT_DIR/scripts/inject-secrets.sh" "$CASE_OPENWRT_DIR" >"$CASE_LOG" 2>&1
}

test_injects_token() {
  new_case "inject"
  write_ddns

  run_inject false "$TOKEN" || {
    cat "$CASE_LOG" >&2 || true
    fail "注入密钥时脚本返回失败"
  }

  assert_not_contains "$CASE_DDNS" "$PLACEHOLDER"
  assert_count "$CASE_DDNS" "$TOKEN" 1
  assert_count "$CASE_DDNS" "option password" 1
  [ "$(file_mode "$CASE_DDNS")" = 644 ] || fail "注入后文件权限被改变：$(file_mode "$CASE_DDNS")"
  assert_contains "$CASE_LOG" "已注入 DDNS_CF_API_TOKEN"
  assert_contains "$CASE_LOG" "1 处"
  assert_not_contains "$CASE_LOG" "$TOKEN"

  # 临时文件必须清理干净，目录里只保留 ddns。
  [ "$(find "$(dirname "$CASE_DDNS")" -type f | wc -l | tr -d '[:space:]')" = 1 ] \
    || fail "注入后残留了临时文件"

  pass "用环境变量替换占位符并保留文件权限"
}

test_masks_secret_in_actions() {
  new_case "mask"
  write_ddns

  run_inject false "$TOKEN" true || {
    cat "$CASE_LOG" >&2 || true
    fail "GitHub Actions 模式注入失败"
  }

  assert_contains "$CASE_LOG" "::add-mask::"
  pass "GitHub Actions 模式下输出 ::add-mask::"
}

test_missing_secret_is_warning_by_default() {
  new_case "missing-default"
  write_ddns

  run_inject false "" || {
    cat "$CASE_LOG" >&2 || true
    fail "默认模式下缺少密钥不应终止构建"
  }

  assert_count "$CASE_DDNS" "$PLACEHOLDER" 1
  assert_contains "$CASE_LOG" "未设置 DDNS_CF_API_TOKEN"
  pass "默认模式下缺少密钥只警告并保留占位符"
}

test_missing_secret_fails_when_required() {
  new_case "missing-required"
  write_ddns

  if run_inject true ""; then
    fail "BUILD_SECRETS_REQUIRED=true 时缺少密钥应终止构建"
  fi

  assert_count "$CASE_DDNS" "$PLACEHOLDER" 1
  assert_contains "$CASE_LOG" "缺少构建期密钥"
  pass "strict 模式下缺少密钥终止构建"
}

test_second_run_is_idempotent() {
  new_case "idempotent"
  write_ddns

  run_inject false "$TOKEN" || fail "第一次注入失败"
  run_inject false "$TOKEN" || {
    cat "$CASE_LOG" >&2 || true
    fail "第二次注入不应失败"
  }

  assert_count "$CASE_DDNS" "$TOKEN" 1
  assert_contains "$CASE_LOG" "没有找到"
  pass "重复运行不会重复写入密钥"
}

test_missing_target_only_warns() {
  new_case "missing-target"
  rm -f "$CASE_DDNS"

  run_inject false "$TOKEN" || {
    cat "$CASE_LOG" >&2 || true
    fail "目标文件不存在时不应终止构建"
  }

  assert_contains "$CASE_LOG" "不存在 etc/config/ddns"
  pass "目标文件不存在时给出警告并继续"
}

test_rejects_path_traversal() {
  new_case "traversal"
  write_ddns
  printf 'DDNS_CF_API_TOKEN|../escape|%s\n' "$PLACEHOLDER" \
    >"$CASE_PROJECT_DIR/configs/build-secrets.conf"

  if run_inject false "$TOKEN"; then
    fail "清单中的 ../ 路径应被拒绝"
  fi

  assert_contains "$CASE_LOG" "相对路径"
  pass "拒绝清单中的路径穿越"
}

test_special_characters_are_literal() {
  new_case "special"
  write_ddns

  local special="a\\b&c\$d/ef"
  run_inject false "$special" || {
    cat "$CASE_LOG" >&2 || true
    fail "含特殊字符的密钥注入失败"
  }

  assert_contains "$CASE_DDNS" "option password '$special'"
  assert_not_contains "$CASE_DDNS" "$PLACEHOLDER"
  pass "密钥中的反斜杠、& 和 $ 按字面写入"
}

test_prepare_overlay_integrates_injection() {
  new_case "prepare-overlay"
  mkdir -p "$CASE_PROJECT_DIR/files/etc/config"
  cat >"$CASE_PROJECT_DIR/files/etc/config/ddns" <<EOF
config service 'cpe_ipv6'
	option password '$PLACEHOLDER'
EOF
  rm -f "$CASE_DDNS"

  PROJECT_DIR="$CASE_PROJECT_DIR" \
    BUILD_SECRETS_REQUIRED=true \
    DDNS_CF_API_TOKEN="$TOKEN" \
    bash "$ROOT_DIR/scripts/prepare-overlay.sh" "$CASE_OPENWRT_DIR" >"$CASE_LOG" 2>&1 || {
    cat "$CASE_LOG" >&2 || true
    fail "prepare-overlay.sh 集成注入失败"
  }

  # overlay 中的副本被替换，项目里的源文件保持不变。
  assert_count "$CASE_DDNS" "$TOKEN" 1
  assert_count "$CASE_PROJECT_DIR/files/etc/config/ddns" "$PLACEHOLDER" 1
  assert_contains "$CASE_LOG" "Overlay 准备完成"
  pass "prepare-overlay.sh 在合并后自动注入密钥"
}

test_injects_token
test_masks_secret_in_actions
test_missing_secret_is_warning_by_default
test_missing_secret_fails_when_required
test_second_run_is_idempotent
test_missing_target_only_warns
test_rejects_path_traversal
test_special_characters_are_literal
test_prepare_overlay_integrates_injection
