#!/usr/bin/env bash

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if python3 --version >/dev/null 2>&1; then
  python3 "$SCRIPT_DIR/aic8800_compat_test.py"
else
  python "$SCRIPT_DIR/aic8800_compat_test.py"
fi
