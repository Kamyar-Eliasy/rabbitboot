#!/usr/bin/env bash
# RabbitBoot test runner.
# Usage: ./tests/run_tests.sh [bats-args...]
# Runs ShellCheck (if installed) and the Bats test suites.

set -u

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" >/dev/null 2>&1 && pwd -P) || exit 1
PROJECT_ROOT=$(cd -- "${SCRIPT_DIR}/.." >/dev/null 2>&1 && pwd -P) || exit 1

BATS_BIN=${BATS:-}
if [[ -z $BATS_BIN ]]; then
    if command -v bats >/dev/null 2>&1; then
        BATS_BIN=$(command -v bats)
    fi
fi

if [[ -z $BATS_BIN || ! -x $BATS_BIN ]]; then
    cat >&2 <<'EOF'
ERROR: Bats is not installed.

RabbitBoot tests require Bats (https://github.com/bats-core/bats-core).
Install it with one of the following methods:

  Debian/Ubuntu/Linux Mint:
      sudo apt-get install bats

  Fedora/RHEL/Rocky/AlmaLinux:
      sudo dnf install bats

  openSUSE/SUSE:
      sudo zypper install bats

  From source (no root required):
      git clone https://github.com/bats-core/bats-core.git /tmp/bats-core
      export BATS=/tmp/bats-core/bin/bats
      ./tests/run_tests.sh

  Or install locally:
      git clone https://github.com/bats-core/bats-core.git ~/.local/bats-core
      ~/.local/bats-core/install.sh ~/.local
      export PATH="$HOME/.local/bin:$PATH"
EOF
    exit 1
fi

if command -v shellcheck >/dev/null 2>&1; then
    echo "== ShellCheck =="
    if shellcheck -x "${PROJECT_ROOT}/main.sh" "${PROJECT_ROOT}"/core/*.sh "${PROJECT_ROOT}"/modules/*/module.sh; then
        echo "ShellCheck: OK"
    else
        echo "ShellCheck: issues found" >&2
        exit 1
    fi
else
    echo "ShellCheck: not installed, skipping static analysis."
    echo "Install with: sudo apt-get install shellcheck (or https://www.shellcheck.net/)"
fi

echo
echo "== Bats tests =="
cd -- "$PROJECT_ROOT" || exit 1
exec "$BATS_BIN" "$@" "${PROJECT_ROOT}/tests/unit" "${PROJECT_ROOT}/tests/integration"
