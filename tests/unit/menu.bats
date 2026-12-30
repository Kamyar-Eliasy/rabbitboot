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
    menu_state_init
}

teardown() {
    teardown_rabbitboot_env
}

# Enter once asks for confirmation; the second Enter advances a stage.
menu_advance() {
    menu_handle_key ENTER
    menu_handle_key ENTER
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
    run menu_render_install
    [ "$status" -eq 0 ]
    [[ $output == *"Software Installation"* ]]
    [[ $output == *"[ ] Alpha Install"* ]]
    [[ $output == *"[ ] Gamma Install"* ]]
    [[ $output != *"Beta Config"* ]]
    [[ $output != *"M_S_"* ]]

    run menu_render_config
    [ "$status" -eq 0 ]
    [[ $output == *"System Configuration"* ]]
    [[ $output == *"[ ] Beta Config"* ]]
    [[ $output != *"Alpha Install"* ]]
    [[ $output != *"C_S_"* ]]
}

@test "menu shows message when a category has no valid modules" {
    rm -rf "$MODULES_DIR/C_S_beta"
    module_discover
    menu_build_map
    menu_state_init
    run menu_render_config
    [[ $output == *"No configuration modules available"* ]]
    [[ $output != *"Beta Config"* ]]
}

@test "menu stages display only their own module category and hide prefixes" {
    make_module M_S_docker "Docker" "container runtime"
    make_module C_S_timezone "Timezone" "system timezone"
    module_discover
    menu_build_map
    menu_state_init

    run menu_render_install
    [[ $output == *"Docker"* ]]
    [[ $output != *"Timezone"* ]]
    [[ $output != *"M_S_"* ]]
    [[ $output != *"C_S_"* ]]

    run menu_render_config
    [[ $output == *"Timezone"* ]]
    [[ $output != *"Docker"* ]]
    [[ $output != *"M_S_"* ]]
    [[ $output != *"C_S_"* ]]
}

@test "space toggles selection and selections persist across stages" {
    # Stage 1: select first install module, move down, select second.
    menu_handle_key SPACE
    menu_handle_key DOWN
    menu_handle_key SPACE
    [ "${MENU_INSTALL_SELECTED[0]}" -eq 1 ]
    [ "${MENU_INSTALL_SELECTED[1]}" -eq 1 ]

    # Enter twice moves to configuration stage.
    menu_advance
    [ "$MENU_STAGE" = "config" ]

    # Select config module, go back with B, verify both stages preserved.
    menu_handle_key SPACE
    [ "${MENU_CONFIG_SELECTED[0]}" -eq 1 ]
    menu_handle_key BACK
    [ "$MENU_STAGE" = "install" ]
    [ "${MENU_INSTALL_SELECTED[0]}" -eq 1 ]
    [ "${MENU_INSTALL_SELECTED[1]}" -eq 1 ]

    menu_advance
    [ "$MENU_STAGE" = "config" ]
    [ "${MENU_CONFIG_SELECTED[0]}" -eq 1 ]

    # Space again deselects.
    menu_handle_key SPACE
    [ "${MENU_CONFIG_SELECTED[0]}" -eq 0 ]
}

@test "enter asks for confirmation and a second enter advances the stage" {
    menu_handle_key ENTER
    [ "$MENU_STAGE" = "install" ]
    [ "$MENU_CONFIRM_STAGE" = "install" ]
    [[ $MENU_MESSAGE == *"Press ENTER again"* ]]
    run menu_render_install
    [[ $output == *"Press ENTER again to continue to System Configuration."* ]]

    # Any other key cancels the pending confirmation.
    menu_handle_key DOWN
    [ -z "$MENU_CONFIRM_STAGE" ]
    [ -z "$MENU_MESSAGE" ]

    menu_handle_key ENTER
    menu_handle_key ENTER
    [ "$MENU_STAGE" = "config" ]
    [ -z "$MENU_CONFIRM_STAGE" ]

    menu_handle_key ENTER
    [ "$MENU_STAGE" = "config" ]
    [ "$MENU_CONFIRM_STAGE" = "config" ]
    run menu_render_config
    [[ $output == *"Press ENTER again to continue to Final Confirmation."* ]]
    menu_handle_key ENTER
    [ "$MENU_STAGE" = "review" ]
    [ -z "$MENU_CONFIRM_STAGE" ]

    # Final Confirmation keeps its own actions and needs no extra confirmation.
    menu_handle_key SPACE
    [ "$MENU_STAGE" = "review" ]
    menu_handle_key BACK
    [ "$MENU_STAGE" = "config" ]
    menu_handle_key SPACE
    menu_advance
    [ "$MENU_STAGE" = "review" ]
    local rc=0
    menu_handle_key ENTER || rc=$?
    [ "$rc" -eq 2 ]
}

@test "installation stage can continue with no modules selected" {
    menu_advance
    [ "$MENU_STAGE" = "config" ]
    [ "$(menu_selected_count install)" -eq 0 ]
}

@test "final confirmation with no selections shows a message and prevents execution" {
    menu_advance
    menu_advance
    [ "$MENU_STAGE" = "review" ]
    [ "$(menu_selected_count total)" -eq 0 ]

    run menu_render_review
    [[ $output == *"Selected Modules: 0"* ]]
    [[ $output == *"No modules selected. Select at least one module to execute."* ]]

    local rc=0
    menu_handle_key ENTER || rc=$?
    [ "$rc" -eq 0 ]
    [ "$MENU_STAGE" = "review" ]
    [ "${#MENU_RESULT_IDS[@]}" -eq 0 ]
    [[ $MENU_MESSAGE == *"No modules selected"* ]]
}

@test "installation-only selection reaches review and builds only installation IDs" {
    # Select Alpha Install only; skip configuration selection.
    menu_handle_key SPACE
    menu_advance
    menu_advance
    [ "$MENU_STAGE" = "review" ]

    run menu_render_review
    [[ $output == *"Selected Modules: 1"* ]]
    [[ $output == *"[x] Alpha Install"* ]]
    [[ $output != *"[x] Beta Config"* ]]

    local rc=0
    menu_handle_key ENTER || rc=$?
    [ "$rc" -eq 2 ]
    [ "${MENU_RESULT_IDS[*]}" = "1" ]
}

@test "configuration-only selection reaches review and builds only configuration IDs" {
    # Skip installation selection, select Beta Config only.
    menu_advance
    menu_handle_key SPACE
    menu_advance
    [ "$MENU_STAGE" = "review" ]

    run menu_render_review
    [[ $output == *"Selected Modules: 1"* ]]
    [[ $output != *"[x] Alpha Install"* ]]
    [[ $output == *"[x] Beta Config"* ]]

    local rc=0
    menu_handle_key ENTER || rc=$?
    [ "$rc" -eq 2 ]
    [ "${MENU_RESULT_IDS[*]}" = "3" ]
}

@test "review displays only selected modules and correct counts" {
    # Select one install module and one config module.
    menu_handle_key SPACE
    menu_advance
    menu_handle_key SPACE
    menu_advance
    [ "$MENU_STAGE" = "review" ]

    run menu_render_review
    [ "$status" -eq 0 ]
    [[ $output == *"Final Confirmation"* ]]
    [[ $output == *"Selected Modules: 2"* ]]
    [[ $output == *"Software Installation"* ]]
    [[ $output == *"System Configuration"* ]]
    [[ $output == *"[x] Alpha Install"* ]]
    [[ $output == *"[x] Beta Config"* ]]
    [[ $output != *"Gamma Install"* ]]
    [[ $output != *"M_S_"* ]]
    [[ $output != *"C_S_"* ]]
}

@test "review confirms with install modules before config modules" {
    # Select second install, then first install, then config.
    menu_handle_key DOWN
    menu_handle_key SPACE
    menu_handle_key UP
    menu_handle_key SPACE
    menu_advance
    menu_handle_key SPACE
    menu_advance
    [ "$MENU_STAGE" = "review" ]

    local rc=0
    menu_handle_key ENTER || rc=$?
    [ "$rc" -eq 2 ]
    # IDs 1,2 are install (Alpha, Gamma), ID 3 is config (Beta).
    [ "${MENU_RESULT_IDS[*]}" = "1 2 3" ]
}

@test "review back actions return to previous stages and preserve selections" {
    menu_handle_key SPACE
    menu_advance
    menu_handle_key SPACE
    menu_advance
    [ "$MENU_STAGE" = "review" ]
    [ "$MENU_REVIEW_CURSOR" -eq 0 ]

    # Back to Configuration.
    menu_handle_key DOWN
    local rc=0
    menu_handle_key ENTER || rc=$?
    [ "$rc" -eq 0 ]
    [ "$MENU_STAGE" = "config" ]
    [ "${MENU_INSTALL_SELECTED[0]}" -eq 1 ]
    [ "${MENU_CONFIG_SELECTED[0]}" -eq 1 ]
    [ "${#MENU_RESULT_IDS[@]}" -eq 0 ]

    # Forward again (with its confirmation), then back via B from review.
    menu_advance
    [ "$MENU_STAGE" = "review" ]
    menu_handle_key BACK
    [ "$MENU_STAGE" = "config" ]
    [ "${MENU_CONFIG_SELECTED[0]}" -eq 1 ]
    menu_advance
    [ "$MENU_STAGE" = "review" ]

    # Back to Installation.
    menu_handle_key DOWN
    menu_handle_key DOWN
    rc=0
    menu_handle_key ENTER || rc=$?
    [ "$rc" -eq 0 ]
    [ "$MENU_STAGE" = "install" ]
    [ "${MENU_INSTALL_SELECTED[0]}" -eq 1 ]
    [ "${MENU_CONFIG_SELECTED[0]}" -eq 1 ]
    [ "${#MENU_RESULT_IDS[@]}" -eq 0 ]

    # Forward again and confirm; both preserved selections are included in order.
    menu_advance
    menu_advance
    [ "$MENU_STAGE" = "review" ]
    rc=0
    menu_handle_key ENTER || rc=$?
    [ "$rc" -eq 2 ]
    [ "${MENU_RESULT_IDS[*]}" = "1 3" ]
}

@test "cancel clears the session and returns to the initial menu state" {
    menu_handle_key SPACE
    menu_advance
    menu_handle_key SPACE
    menu_advance
    [ "$MENU_STAGE" = "review" ]

    menu_handle_key DOWN
    menu_handle_key DOWN
    menu_handle_key DOWN
    [ "$MENU_REVIEW_CURSOR" -eq 3 ]
    local rc=0
    menu_handle_key ENTER || rc=$?
    [ "$rc" -eq 0 ]
    [ "$MENU_STAGE" = "install" ]
    [ "$MENU_INSTALL_CURSOR" -eq 0 ]
    [ "$MENU_CONFIG_CURSOR" -eq 0 ]
    [ "$MENU_REVIEW_CURSOR" -eq 0 ]
    [ "$(menu_selected_count install)" -eq 0 ]
    [ "$(menu_selected_count config)" -eq 0 ]
    [ "${MENU_INSTALL_SELECTED[0]}" -eq 0 ]
    [ "${MENU_CONFIG_SELECTED[0]}" -eq 0 ]
    [ "${#MENU_RESULT_IDS[@]}" -eq 0 ]
    [[ $MENU_MESSAGE == *"Selection cancelled"* ]]

    # A fresh session starts with no old selections.
    menu_handle_key SPACE
    [ "$(menu_selected_count install)" -eq 1 ]
    menu_advance
    [ "$(menu_selected_count config)" -eq 0 ]
    menu_advance
    rc=0
    menu_handle_key ENTER || rc=$?
    [ "$rc" -eq 2 ]
    [ "${MENU_RESULT_IDS[*]}" = "1" ]
}

@test "review lists all four actions with the highlighted action marked" {
    menu_advance
    menu_advance
    run menu_render_review
    [[ $output == *"> Install and Confirm"* ]]
    [[ $output == *"Back to Configuration"* ]]
    [[ $output == *"Back to Installation"* ]]
    [[ $output == *"Cancel"* ]]
    [[ $output != *"M_S_"* ]]
    [[ $output != *"C_S_"* ]]
}

@test "key reader handles arrow sequences, escape, unknown sequences and EOF" {
    printf '\033[A' > "$TEST_ROOT/key.up"
    menu_read_key < "$TEST_ROOT/key.up"
    [ "$MENU_KEY" = "UP" ]

    printf '\033[B' > "$TEST_ROOT/key.down"
    menu_read_key < "$TEST_ROOT/key.down"
    [ "$MENU_KEY" = "DOWN" ]

    printf '\033OA' > "$TEST_ROOT/key.app.up"
    menu_read_key < "$TEST_ROOT/key.app.up"
    [ "$MENU_KEY" = "UP" ]

    printf '\033' > "$TEST_ROOT/key.escape"
    menu_read_key < "$TEST_ROOT/key.escape"
    [ "$MENU_KEY" = "ESC" ]

    printf '\033[5~' > "$TEST_ROOT/key.unknown"
    menu_read_key < "$TEST_ROOT/key.unknown"
    [ "$MENU_KEY" = "UNKNOWN" ]

    menu_read_key < /dev/null
    [ "$MENU_KEY" = "EOF" ]
}

@test "uppercase and lowercase B and Q keys are handled" {
    menu_decode_key "b"
    [ "$MENU_KEY" = "BACK" ]
    menu_decode_key "B"
    [ "$MENU_KEY" = "BACK" ]
    menu_decode_key "q"
    [ "$MENU_KEY" = "QUIT" ]
    menu_decode_key "Q"
    [ "$MENU_KEY" = "QUIT" ]
    menu_decode_key " "
    [ "$MENU_KEY" = "SPACE" ]
    menu_decode_key $'\r'
    [ "$MENU_KEY" = "ENTER" ]

    menu_handle_key SPACE
    menu_advance
    [ "$MENU_STAGE" = "config" ]
    menu_handle_key BACK
    [ "$MENU_STAGE" = "install" ]
    menu_handle_key ENTER
    [ "$MENU_STAGE" = "install" ]
    menu_handle_key BACK
    [ "$MENU_STAGE" = "install" ]
    [ -z "$MENU_CONFIRM_STAGE" ]

    local rc=0
    menu_handle_key QUIT || rc=$?
    [ "$rc" -eq 1 ]
}

@test "configuration stage can be empty and still reach review" {
    rm -rf "$MODULES_DIR/C_S_beta"
    module_discover
    menu_build_map
    menu_state_init
    menu_handle_key SPACE
    menu_advance
    [ "$MENU_STAGE" = "config" ]
    menu_advance
    [ "$MENU_STAGE" = "review" ]
    run menu_render_review
    [[ $output == *"Selected Modules: 1"* ]]
    [[ $output == *"(none selected)"* ]]
}

@test "completion notice is rendered at top and clears after the first key" {
    MENU_NOTICE="All selected modules completed successfully."
    MENU_NOTICE_LEVEL="success"
    run menu_render_install
    [[ $output == *"[SUCCESS] All selected modules completed successfully."* ]]

    menu_handle_key DOWN
    [ -z "$MENU_NOTICE" ]
    run menu_render_install
    [[ $output != *"All selected modules completed successfully."* ]]
}

@test "failure notice is rendered when a run completes with failures" {
    MENU_NOTICE="Completed with 1 failed module(s)."
    MENU_NOTICE_LEVEL="warn"
    run menu_render_install
    [[ $output == *"[!] Completed with 1 failed module(s)."* ]]
}

@test "notices and selected module names use the expected colors" {
    UI_COLOR=1
    MENU_NOTICE="All selected modules completed successfully."
    MENU_NOTICE_LEVEL="success"
    menu_toggle_selection install 0

    run menu_render_install
    [[ $output == *$'\033[32m[SUCCESS] All selected modules completed successfully.\033[0m'* ]]
    [[ $output == *$'\033[34mAlpha Install\033[0m'* ]]

    menu_toggle_selection install 1
    menu_advance
    menu_advance
    MENU_NOTICE="Completed with 1 failed module(s)."
    MENU_NOTICE_LEVEL="warn"
    run menu_render_review
    [[ $output == *$'\033[31m[!] Completed with 1 failed module(s).\033[0m'* ]]
    [[ $output == *$'\033[34mAlpha Install\033[0m'* ]]
    [[ $output == *$'\033[34mGamma Install\033[0m'* ]]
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
