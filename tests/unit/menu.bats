#!/usr/bin/env bats
# Unit tests: dynamic menu generation and selection validation.

load ../test_helper

setup() {
    setup_rabbitboot_env
    make_module M_S_alpha "Alpha Install" "desc alpha"
    make_module M_S_gamma "Gamma Install" "desc gamma"
    make_module C_S_beta "Beta Config" "desc beta"
    module_discover
    menu_build_map
}

teardown() {
    teardown_rabbitboot_env
}

@test "menu map assigns sequential IDs: install first, then configure" {
    [ "$MENU_COUNT" -eq 3 ]
    [ "${MENU_NAMES[0]}" = "Alpha Install" ]
    [ "${MENU_NAMES[1]}" = "Gamma Install" ]
    [ "${MENU_NAMES[2]}" = "Beta Config" ]
    [ "${MENU_CATS[0]}" = "install" ]
    [ "${MENU_CATS[2]}" = "config" ]
}

@test "menu is generated dynamically from discovered modules" {
    run menu_render
    [ "$status" -eq 0 ]
    [[ $output == *"[1] Alpha Install"* ]]
    [[ $output == *"[2] Gamma Install"* ]]
    [[ $output == *"[3] Beta Config"* ]]
    [[ $output == *"[ INSTALL ]"* ]]
    [[ $output == *"[ CONFIGURE ]"* ]]
    [[ $output == *"[0] Exit"* ]]
}

@test "menu shows message when a category has no valid modules" {
    rm -rf "$MODULES_DIR/C_S_beta"
    module_discover
    run menu_render
    [[ $output == *"No valid CONFIGURE modules available"* ]]
    [[ $output != *"Beta Config"* ]]
}

@test "single selection is accepted" {
    parse_selection "2"
    [ "$SELECTION_MODE" = "run" ]
    [ "${SELECTION_IDS[*]}" = "2" ]
}

@test "multiple selection preserves entered order" {
    parse_selection "3.1.2"
    [ "$SELECTION_MODE" = "run" ]
    [ "${#SELECTION_IDS[@]}" -eq 3 ]
    [ "${SELECTION_IDS[0]}" = "3" ]
    [ "${SELECTION_IDS[1]}" = "1" ]
    [ "${SELECTION_IDS[2]}" = "2" ]
}

@test "help request is parsed and is not a run" {
    parse_selection "1_help"
    [ "$SELECTION_MODE" = "help" ]
    [ "$SELECTION_HELP_ID" -eq 1 ]
    [ "${#SELECTION_IDS[@]}" -eq 0 ]
}

@test "zero selects exit and cannot be mixed with modules" {
    parse_selection "0"
    [ "$SELECTION_MODE" = "exit" ]

    local rc=0
    parse_selection "0.1" || rc=$?
    [ "$rc" -ne 0 ]
    [ "$SELECTION_MODE" = "invalid" ]

    rc=0
    parse_selection "1.0" || rc=$?
    [ "$rc" -ne 0 ]
    [[ $SELECTION_ERROR == *"Exit"* ]]
}

@test "rejects empty input" {
    local rc=0
    parse_selection "" || rc=$?
    [ "$rc" -ne 0 ]
    [[ $SELECTION_ERROR == *"Empty input"* ]]

    rc=0
    parse_selection "   " || rc=$?
    [ "$rc" -ne 0 ]
}

@test "rejects invalid characters and whitespace" {
    local bad rc
    for bad in "abc" "1;rm -rf /" "1,2" "1 2" '$1' "1.2a"; do
        rc=0
        parse_selection "$bad" || rc=$?
        [ "$rc" -ne 0 ]
        [ "$SELECTION_MODE" = "invalid" ]
    done
}

@test "rejects wrong separators and IDs with leading zeros" {
    local bad rc
    for bad in ".1" "1." "1..2" "1.2." "01" "1.02"; do
        rc=0
        parse_selection "$bad" || rc=$?
        [ "$rc" -ne 0 ]
    done
}

@test "rejects non-existent module IDs" {
    local rc=0
    parse_selection "4" || rc=$?
    [ "$rc" -ne 0 ]
    [[ $SELECTION_ERROR == *"does not exist"* ]]

    rc=0
    parse_selection "1.99" || rc=$?
    [ "$rc" -ne 0 ]
}

@test "rejects duplicate module IDs" {
    local rc=0
    parse_selection "1.1" || rc=$?
    [ "$rc" -ne 0 ]
    [[ $SELECTION_ERROR == *"Duplicate"* ]]

    rc=0
    parse_selection "2.1.2" || rc=$?
    [ "$rc" -ne 0 ]
}

@test "rejects incorrect help syntax and unknown help IDs" {
    local bad rc
    for bad in "help" "1_help_help" "_help" "1_help.2" "9_help" "0_help" "1_h"; do
        rc=0
        parse_selection "$bad" || rc=$?
        [ "$rc" -ne 0 ]
        [ "$SELECTION_MODE" = "invalid" ]
    done
}

@test "rejects excessively long input" {
    local long_input="1"
    while (( ${#long_input} < MAX_INPUT_LEN + 10 )); do long_input+=".1"; done
    local rc=0
    parse_selection "$long_input" || rc=$?
    [ "$rc" -ne 0 ]
    [[ $SELECTION_ERROR == *"too long"* ]]
}

@test "help displays metadata and never executes the module" {
    MARKER="$TEST_ROOT/help.marker"
    make_module M_S_marker "Marker Module" "Help description line" 0 "$MARKER"
    module_discover
    menu_build_map
    local marker_id="" i
    for i in "${!MENU_NAMES[@]}"; do
        if [ "${MENU_NAMES[i]}" = "Marker Module" ]; then marker_id=$((i + 1)); fi
    done
    [ -n "$marker_id" ]

    run show_help "$marker_id"
    [ "$status" -eq 0 ]
    [[ $output == *"Marker Module"* ]]
    [[ $output == *"Help description line"* ]]
    [[ $output == *"not executed"* ]]
    [ ! -e "$MARKER" ]
}

@test "very long numeric IDs do not overflow or crash" {
    local rc=0
    parse_selection "999999999999999999999999999999999999999999999" || rc=$?
    [ "$rc" -ne 0 ]
    [ "$SELECTION_MODE" = "invalid" ]
    [[ $SELECTION_ERROR == *"does not exist"* ]]

    rc=0
    parse_selection "1.99999999999999999999999999999999999999999999" || rc=$?
    [ "$rc" -ne 0 ]
    [[ $SELECTION_ERROR == *"does not exist"* ]]

    rc=0
    parse_selection "999999999999999999999999999999999999999999999_help" || rc=$?
    [ "$rc" -ne 0 ]
    [[ $SELECTION_ERROR == *"does not exist"* ]]

    parse_selection "1"
    [ "$SELECTION_MODE" = "run" ]
    [ "${SELECTION_IDS[*]}" = "1" ]
}
