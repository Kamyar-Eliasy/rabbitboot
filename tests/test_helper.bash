#!/usr/bin/env bash
# Shared Bats helpers. All tests run against temporary copies; host OS is never modified.

PROJECT_ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)

# Create a fresh isolated RabbitBoot tree and load core libraries.
setup_rabbitboot_env() {
    TEST_ROOT=$(mktemp -d "${TMPDIR:-/tmp}/rabbitboot-test.XXXXXX")
    mkdir -p "$TEST_ROOT/modules" "$TEST_ROOT/logs" "$TEST_ROOT/tmp"
    cp -r "$PROJECT_ROOT/core" "$TEST_ROOT/core"
    cp "$PROJECT_ROOT/main.sh" "$TEST_ROOT/main.sh"
    cp -r "$PROJECT_ROOT/modules" "$TEST_ROOT/modules-src"

    export RABBITBOOT_ROOT="$TEST_ROOT"
    export TMP_DIR="$TEST_ROOT/tmp"
    export MODULES_DIR="$TEST_ROOT/modules"
    export NO_COLOR=1

    # shellcheck source=/dev/null
    source "$TEST_ROOT/core/ui.sh"
    # shellcheck source=/dev/null
    source "$TEST_ROOT/core/logger.sh"
    # shellcheck source=/dev/null
    source "$TEST_ROOT/core/system_info.sh"
    # shellcheck source=/dev/null
    source "$TEST_ROOT/core/package_manager.sh"
    # shellcheck source=/dev/null
    source "$TEST_ROOT/core/connectivity.sh"
    # shellcheck source=/dev/null
    source "$TEST_ROOT/core/module_discovery.sh"
    # shellcheck source=/dev/null
    source "$TEST_ROOT/core/module_executor.sh"
    # shellcheck source=/dev/null
    source "$TEST_ROOT/core/menu.sh"
    # shellcheck source=/dev/null
    source "$TEST_ROOT/core/validator.sh"
    # shellcheck source=/dev/null
    source "$TEST_ROOT/core/cleanup.sh"

    RABBITBOOT_ROOT="$TEST_ROOT"
    MENU_COUNT=0
    CLEANUP_DONE=0
    SPINNER_PID=""
    SPINNER_ACTIVE=0
    DISCOVERY_DONE=0
}

teardown_rabbitboot_env() {
    stop_spinner 2>/dev/null || true
    if [[ -n ${TEST_ROOT:-} && -d ${TEST_ROOT:-} && $TEST_ROOT == *"/rabbitboot-test."* ]]; then
        chmod -R u+rwX -- "$TEST_ROOT" 2>/dev/null || true
        rm -rf -- "$TEST_ROOT"
    fi
}

# make_module <name> <display name> <description> [exit_code] [marker_file]
make_module() {
    local name=$1 display=$2 desc=$3 code=${4:-0} marker=${5:-}
    local dir="$MODULES_DIR/$name"
    mkdir -p "$dir"
    cat > "$dir/info.txt" <<EOF
$display
$desc
EOF
    if [[ -n $marker ]]; then
        cat > "$dir/module.sh" <<EOF
#!/usr/bin/env bash
printf '%s\\n' "$name" >> "$marker"
echo "output of $name"
echo "SECRET_TOKEN=$name-should-not-be-shown" >&2
exit $code
EOF
    else
        cat > "$dir/module.sh" <<EOF
#!/usr/bin/env bash
echo "output of $name"
exit $code
EOF
    fi
    chmod +x "$dir/module.sh"
}

# Create a fake command in FAKE_BIN that exits with the given code.
make_fake_cmd() {
    local name=$1 code=$2
    mkdir -p "$FAKE_BIN"
    cat > "$FAKE_BIN/$name" <<EOF
#!/usr/bin/env bash
exit $code
EOF
    chmod +x "$FAKE_BIN/$name"
}
