#!/usr/bin/env bash

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/common.sh
source "$SCRIPT_DIR/common.sh"

usage() {
  cat <<'EOF'
用法: run-checks.sh

依次执行：
  1. 所有 scripts/tests 的 bash -n
  2. ShellCheck（可用时）
  3. actionlint（可用时）
  4. tests/test-*.sh

环境变量：
  RUN_CHECKS_SKIP       空格分隔的测试文件名，用于跳过本地缺少依赖的测试
                        例如：RUN_CHECKS_SKIP="test-photonicat2-packages.sh"
  REQUIRE_SHELLCHECK=1  未安装 shellcheck 时直接失败（CI 使用）
  REQUIRE_ACTIONLINT=1  未安装 actionlint 时直接失败（CI 使用）
EOF
}

case "${1:-}" in
  -h|--help)
    usage
    exit 0
    ;;
  "") ;;
  *)
    usage
    die "未知参数：$1"
    ;;
esac

PROJECT_DIR="${PROJECT_DIR:-$(project_dir)}"
cd "$PROJECT_DIR"

if [ "${BASH_VERSINFO[0]:-0}" -lt 4 ]; then
  die "需要 Bash >= 4（当前 ${BASH_VERSION}）。macOS 请使用 Homebrew 安装的新版 bash 运行。"
fi

# 让测试内部调用的 bash 也使用当前解释器，避免 macOS /bin/bash 3.2 混入。
bash_bin="$(command -v "$BASH" 2>/dev/null || printf '%s' "$BASH")"
bash_dir="$(cd "$(dirname "$bash_bin")" && pwd)"
case ":$PATH:" in
  *":$bash_dir:"*) ;;
  *) PATH="$bash_dir:$PATH"; export PATH ;;
esac

log "Bash 语法检查"
find scripts tests -type f -name '*.sh' -print0 | xargs -0 -n1 "$bash_bin" -n

if command -v shellcheck >/dev/null 2>&1; then
  log "ShellCheck"
  find scripts tests -type f -name '*.sh' -print0 | xargs -0 shellcheck -x
elif [ "${REQUIRE_SHELLCHECK:-0}" = 1 ]; then
  die "未安装 shellcheck"
else
  warn "未安装 shellcheck，跳过 ShellCheck"
fi

if command -v actionlint >/dev/null 2>&1; then
  log "actionlint"
  if command -v shellcheck >/dev/null 2>&1; then
    actionlint -no-color -shellcheck "$(command -v shellcheck)" .github/workflows/*.yml
  else
    actionlint -no-color -shellcheck "" .github/workflows/*.yml
  fi
elif [ "${REQUIRE_ACTIONLINT:-0}" = 1 ]; then
  die "未安装 actionlint"
else
  warn "未安装 actionlint，跳过 workflow 校验"
fi

tests_run=0
for test_script in tests/test-*.sh; do
  [ -f "$test_script" ] || continue
  test_name="${test_script##*/}"
  case " ${RUN_CHECKS_SKIP:-} " in
    *" $test_name "*)
      warn "跳过 $test_name（RUN_CHECKS_SKIP）"
      continue
      ;;
  esac
  log "测试：$test_name"
  "$bash_bin" "$test_script"
  tests_run=$((tests_run + 1))
done

if [ "$tests_run" -eq 0 ]; then
  die "没有执行任何测试，请检查 tests/ 目录或 RUN_CHECKS_SKIP"
fi

if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
  {
    printf '## 统一校验\n\n'
    printf -- '- bash -n、ShellCheck、actionlint\n'
    printf -- '- 回归测试：%s 个全部通过\n' "$tests_run"
  } >> "$GITHUB_STEP_SUMMARY"
fi

log "全部校验通过（$tests_run 个测试）"
