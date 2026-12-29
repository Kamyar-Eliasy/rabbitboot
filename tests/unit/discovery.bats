#!/usr/bin/env bats
# Unit tests: module discovery and validation.

load ../test_helper

setup() {
    setup_rabbitboot_env
    MARKER="$TEST_ROOT/executed.marker"
    export MARKER
}

teardown() {
    teardown_rabbitboot_env
}

@test "discovers valid install and config modules with counts" {
    make_module M_S_alpha "Alpha Install" "First description line
Second description line" 0 "$MARKER"
    make_module C_S_beta "Beta Config" "Config description" 0 "$MARKER"

    module_discover
    [ "$?" -eq 0 ]
    [ "$INSTALL_VALID_COUNT" -eq 1 ]
    [ "$INSTALL_INVALID_COUNT" -eq 0 ]
    [ "$CONFIG_VALID_COUNT" -eq 1 ]
    [ "$CONFIG_INVALID_COUNT" -eq 0 ]
    [ "${INSTALL_MODULE_NAMES[0]}" = "Alpha Install" ]
    [ "${INSTALL_MODULE_DESCS[0]}" = $'First description line\nSecond description line' ]
    [ "${CONFIG_MODULE_NAMES[0]}" = "Beta Config" ]
}

@test "discovery never executes module.sh" {
    make_module M_S_alpha "Alpha" "Desc" 0 "$MARKER"
    make_module C_S_beta "Beta" "Desc" 0 "$MARKER"

    module_discover
    [ ! -e "$MARKER" ]
}

@test "rejects incorrect directory prefixes as invalid" {
    make_module M_S_ok "OK" "desc"
    make_module M_X_bad "Bad Prefix" "desc"
    make_module X_S_weird "Weird Prefix" "desc"

    module_discover
    [ "$INSTALL_VALID_COUNT" -eq 1 ]
    [ "$INSTALL_INVALID_COUNT" -eq 2 ]
    [ "$CONFIG_INVALID_COUNT" -eq 0 ]
}

@test "rejects malformed module names with recognized prefix" {
    make_module "M_S_" "Empty Name" "desc"
    make_module "C_S_bad name" "Bad Name" "desc"

    module_discover
    [ "$INSTALL_VALID_COUNT" -eq 0 ]
    [ "$INSTALL_INVALID_COUNT" -eq 1 ]
    [ "$CONFIG_VALID_COUNT" -eq 0 ]
    [ "$CONFIG_INVALID_COUNT" -eq 1 ]
}

@test "rejects module missing module.sh" {
    make_module M_S_noscript "No Script" "desc"
    rm -f "$MODULES_DIR/M_S_noscript/module.sh"

    module_discover
    [ "$INSTALL_VALID_COUNT" -eq 0 ]
    [ "$INSTALL_INVALID_COUNT" -eq 1 ]
}

@test "rejects module missing info.txt" {
    make_module M_S_noinfo "No Info" "desc"
    rm -f "$MODULES_DIR/M_S_noinfo/info.txt"

    module_discover
    [ "$INSTALL_VALID_COUNT" -eq 0 ]
    [ "$INSTALL_INVALID_COUNT" -eq 1 ]
}

@test "rejects non-executable module.sh" {
    make_module M_S_noexec "No Exec" "desc"
    chmod -x "$MODULES_DIR/M_S_noexec/module.sh"

    module_discover
    [ "$INSTALL_VALID_COUNT" -eq 0 ]
    [ "$INSTALL_INVALID_COUNT" -eq 1 ]
}

@test "rejects empty and whitespace-only info.txt" {
    make_module M_S_empty "Empty" "desc"
    : > "$MODULES_DIR/M_S_empty/info.txt"

    make_module M_S_spaces "Spaces" "desc"
    printf '   \n\t\n' > "$MODULES_DIR/M_S_spaces/info.txt"

    module_discover
    [ "$INSTALL_VALID_COUNT" -eq 0 ]
    [ "$INSTALL_INVALID_COUNT" -eq 2 ]
}

@test "ignores unrelated directories and files" {
    make_module M_S_ok "OK" "desc"
    mkdir -p "$MODULES_DIR/random_notes" "$MODULES_DIR/.hidden"
    touch "$MODULES_DIR/README.md" "$MODULES_DIR/.gitkeep"

    module_discover
    [ "$INSTALL_VALID_COUNT" -eq 1 ]
    [ "$INSTALL_INVALID_COUNT" -eq 0 ]
    [ "$CONFIG_INVALID_COUNT" -eq 0 ]
}

@test "rejects symbolic-linked module directories" {
    make_module M_S_real "Real" "desc"
    ln -s "$MODULES_DIR/M_S_real" "$MODULES_DIR/M_S_link"
    ln -s /etc "$MODULES_DIR/C_S_etc"

    module_discover
    [ "$INSTALL_VALID_COUNT" -eq 1 ]
    [ "$INSTALL_INVALID_COUNT" -eq 1 ]
    [ "$CONFIG_VALID_COUNT" -eq 0 ]
    [ "$CONFIG_INVALID_COUNT" -eq 1 ]
}

@test "handles missing modules directory without crashing" {
    rm -rf "$MODULES_DIR"
    local rc=0
    module_discover || rc=$?
    [ "$rc" -ne 0 ]
    [ "$INSTALL_VALID_COUNT" -eq 0 ]
    [ "$CONFIG_VALID_COUNT" -eq 0 ]
}

@test "first non-empty line is the display name and info.txt is never executed" {
    local dir="$MODULES_DIR/M_S_meta"
    mkdir -p "$dir"
    printf '\n\n  Meta Name  \nLine one\n\nLine two\n\n' > "$dir/info.txt"
    printf '#!/usr/bin/env bash\nexit 0\n' > "$dir/module.sh"
    chmod +x "$dir/module.sh"

    module_discover
    [ "$INSTALL_VALID_COUNT" -eq 1 ]
    [ "${INSTALL_MODULE_NAMES[0]}" = "Meta Name" ]
    [ "${INSTALL_MODULE_DESCS[0]}" = $'Line one\n\nLine two' ]
}

@test "discovery display reports per-category counts" {
    make_module M_S_ok "OK" "desc"
    make_module C_S_broken "Broken" "desc"
    rm -f "$MODULES_DIR/C_S_broken/info.txt"
    module_discover

    run module_discovery_display
    [[ $output == *"INSTALL:"* ]]
    [[ $output == *"Valid modules: 1"* ]]
    [[ $output == *"Invalid modules: 0"* ]]
    [[ $output == *"CONFIGURE:"* ]]
    [[ $output == *"Invalid modules: 1"* ]]
}

@test "empty category produces a clear message" {
    make_module M_S_ok "OK" "desc"
    module_discover

    run module_discovery_display
    [[ $output == *"No valid CONFIGURE modules found."* ]]
}
