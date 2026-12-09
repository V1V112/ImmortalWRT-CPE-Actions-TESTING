#!/usr/bin/env bash

# 构建期密钥注入
#
# 按 configs/build-secrets.conf 的映射，把环境变量中的真实密钥写入
# ImmortalWrt 构建目录的 rootfs overlay（$OPENWRT_DIR/files），
# 使私人配置仓库只需提交占位符。
#
# 用法: inject-secrets.sh <openwrt-dir> [manifest]
#
# 环境变量:
#   DDNS_CF_API_TOKEN        清单第一列声明的变量，从环境读取真实值
#   BUILD_SECRETS_REQUIRED   占位符存在但密钥为空时是否终止，默认 false
#   BUILD_SECRETS_MANIFEST   清单路径，默认 <项目>/configs/build-secrets.conf
#   GITHUB_ACTIONS           在 GitHub Actions 中自动屏蔽密钥输出
#   GITHUB_STEP_SUMMARY      写入 Actions 摘要（可选）

set -euo pipefail
# 调用方即使使用 bash -x，也不要把密钥打印到日志。
set +x

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/common.sh
source "$SCRIPT_DIR/common.sh"

OPENWRT_DIR="${1:-${OPENWRT_DIR:-}}"
[ -n "$OPENWRT_DIR" ] || die "用法: $0 <openwrt-dir> [manifest]"
need_dir "$OPENWRT_DIR"

PROJECT_DIR="${PROJECT_DIR:-$(project_dir)}"
MANIFEST="${2:-${BUILD_SECRETS_MANIFEST:-$PROJECT_DIR/configs/build-secrets.conf}}"
REQUIRED="${BUILD_SECRETS_REQUIRED:-false}"
OVERLAY_ROOT="$OPENWRT_DIR/files"

is_enabled() {
  case "${1,,}" in
    1|true|yes|y|on) return 0 ;;
    *) return 1 ;;
  esac
}

# 统计占位符在文件中出现的总次数（同一行多次也会计入）。
count_placeholder() {
  local file="$1"
  local placeholder="$2"

  PLACEHOLDER="$placeholder" awk '
    BEGIN { ph = ENVIRON["PLACEHOLDER"]; n = 0 }
    {
      line = $0
      while ((i = index(line, ph)) > 0) {
        n++
        line = substr(line, i + length(ph))
      }
    }
    END { print n + 0 }
  ' "$file"
}

# 逐行替换占位符。用 index/substr 做字面匹配，占位符里的正则字符不会生效。
# 先写临时文件再覆盖原文件，保留原文件权限和属主。
replace_placeholder() {
  local file="$1"
  local placeholder="$2"
  local value="$3"
  local tmp

  tmp="$(mktemp "${file}.XXXXXX")" || die "无法创建临时文件: $file"
  if ! PLACEHOLDER="$placeholder" SECRET_VALUE="$value" awk '
    BEGIN { ph = ENVIRON["PLACEHOLDER"]; val = ENVIRON["SECRET_VALUE"] }
    {
      line = $0
      out = ""
      while ((i = index(line, ph)) > 0) {
        out = out substr(line, 1, i - 1) val
        line = substr(line, i + length(ph))
      }
      print out line
    }
  ' "$file" >"$tmp"; then
    rm -f "$tmp"
    die "替换占位符失败: $file"
  fi

  if ! cat "$tmp" >"$file"; then
    rm -f "$tmp"
    die "写入目标文件失败: $file"
  fi
  rm -f "$tmp"
}

if [ ! -f "$MANIFEST" ]; then
  log "未找到构建期密钥清单 $MANIFEST，跳过注入"
  exit 0
fi

if [ ! -d "$OVERLAY_ROOT" ]; then
  warn "overlay 目录不存在: $OVERLAY_ROOT，跳过构建期密钥注入"
  exit 0
fi

log "正在注入构建期密钥..."

injected=0
missing=()
summary=()

while IFS='|' read -r env_name rel_path placeholder || [ -n "${env_name:-}" ]; do
  env_name="${env_name%$'\r'}"
  rel_path="${rel_path%$'\r'}"
  placeholder="${placeholder%$'\r'}"

  [ -n "$env_name" ] || continue
  case "$env_name" in
    '#'*) continue ;;
  esac

  if [ -z "$rel_path" ] || [ -z "$placeholder" ]; then
    die "清单格式错误（应为 环境变量名|相对路径|占位符）: $env_name"
  fi
  [[ "$env_name" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || die "清单中的环境变量名不合法: $env_name"
  case "$rel_path" in
    /*|*..*) die "清单目标必须是 overlay 内的相对路径: $rel_path" ;;
  esac

  target="$OVERLAY_ROOT/$rel_path"
  value="${!env_name:-}"

  # GitHub Actions 中提前屏蔽密钥，后续任何输出都不会泄露真实值。
  if [ -n "$value" ] && [ -n "${GITHUB_ACTIONS:-}" ]; then
    printf '::add-mask::%s\n' "$value"
  fi

  if [ ! -f "$target" ]; then
    if [ -n "$value" ]; then
      warn "已设置 $env_name，但 overlay 中不存在 $rel_path，跳过"
    fi
    continue
  fi

  occurrences="$(count_placeholder "$target" "$placeholder")"
  if [ "$occurrences" -eq 0 ]; then
    if [ -n "$value" ]; then
      warn "$rel_path 中没有找到 $env_name 对应的占位符，可能已替换或占位符不一致"
    fi
    continue
  fi

  if [ -z "$value" ]; then
    missing+=("$env_name|$rel_path|$occurrences")
    continue
  fi

  replace_placeholder "$target" "$placeholder" "$value"
  remaining="$(count_placeholder "$target" "$placeholder")"
  [ "$remaining" -eq 0 ] || die "占位符替换不完整: $rel_path（剩余 $remaining 处）"

  injected=$((injected + 1))
  log "已注入 $env_name → $rel_path（$occurrences 处）"
  summary+=("- \`$env_name\` → \`$rel_path\`（$occurrences 处）")
done <"$MANIFEST"

missing_names=()
if [ "${#missing[@]}" -gt 0 ]; then
  for item in "${missing[@]}"; do
    IFS='|' read -r missing_name missing_path missing_count <<<"$item"
    missing_names+=("$missing_name")
    warn "未设置 $missing_name：$missing_path 中的 $missing_count 处占位符将原样保留"
  done

  if is_enabled "$REQUIRED"; then
    die "缺少构建期密钥：${missing_names[*]}。请在仓库 Settings → Secrets and variables → Actions 添加同名 Secret，或在本地 export 后重新构建；如果确实要带着占位符构建，请把 require_build_secrets / BUILD_SECRETS_REQUIRED 设为 false"
  fi

  warn "依赖这些密钥的服务（如 ddns）在固件启动后无法正常工作"
fi

if [ -n "${GITHUB_STEP_SUMMARY:-}" ] && { [ "$injected" -gt 0 ] || [ "${#missing[@]}" -gt 0 ]; }; then
  {
    printf '### 构建期密钥注入\n\n'
    if [ "$injected" -gt 0 ]; then
      printf '已注入：\n\n'
      printf '%s\n' "${summary[@]}"
      printf '\n'
    fi
    if [ "${#missing[@]}" -gt 0 ]; then
      printf '未注入（缺少 Secret）：%s\n' "${missing_names[*]}"
    fi
  } >>"$GITHUB_STEP_SUMMARY" || warn "写入 Actions 摘要失败，已忽略"
fi

if [ "$injected" -gt 0 ]; then
  log "构建期密钥注入完成（$injected 项）"
else
  log "没有需要注入的构建期密钥"
fi
