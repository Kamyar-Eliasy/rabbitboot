#!/usr/bin/env bash
# shellcheck disable=SC2034
# menu.sh - Minimal multi-step terminal menu (Archinstall-inspired).
# Selection state, rendering and key handling only; no modules are executed here.

[[ -n ${_RABBITBOOT_MENU_LOADED:-} ]] && return 0
_RABBITBOOT_MENU_LOADED=1

MENU_DIRS=()
MENU_NAMES=()
MENU_CATS=()
MENU_COUNT=0

# Menu state (preserved between stages while the menu is running).
MENU_STAGE="install"
MENU_INSTALL_CURSOR=0
MENU_CONFIG_CURSOR=0
MENU_REVIEW_CURSOR=0
MENU_MESSAGE=""
MENU_CONFIRM_STAGE=""
MENU_NOTICE=""
MENU_NOTICE_LEVEL="success"
MENU_INSTALL_SELECTED=()
MENU_CONFIG_SELECTED=()
MENU_RESULT_IDS=()

# Terminal state and last decoded key.
MENU_KEY=""
MENU_TERM_ACTIVE=0
MENU_TERM_SAVED=""

MENU_REVIEW_ACTIONS=(
    "Install and Confirm"
    "Back to Configuration"
    "Back to Installation"
    "Cancel"
)

ui_banner() {
    local width=50
    ui_line '=' "$width"
    printf '%*s%s\n' 18 "" "RabbitBoot"
    printf '%*s%s\n' 10 "" "Linux Server Bootstrap"
    ui_line '=' "$width"
}

# Build a stable, sequential ID map (1..N): INSTALL modules first, then CONFIGURE.
menu_build_map() {
    MENU_DIRS=()
    MENU_NAMES=()
    MENU_CATS=()
    local i
    for (( i = 0; i < INSTALL_VALID_COUNT; i++ )); do
        MENU_DIRS+=("${INSTALL_MODULE_DIRS[i]:-}")
        MENU_NAMES+=("${INSTALL_MODULE_NAMES[i]:-}")
        MENU_CATS+=("install")
    done
    for (( i = 0; i < CONFIG_VALID_COUNT; i++ )); do
        MENU_DIRS+=("${CONFIG_MODULE_DIRS[i]:-}")
        MENU_NAMES+=("${CONFIG_MODULE_NAMES[i]:-}")
        MENU_CATS+=("config")
    done
    MENU_COUNT=${#MENU_DIRS[@]}
}

menu_usage() {
    printf 'USAGE\n'
    ui_line '-'
    printf '  Software Installation -> System Configuration -> Final Confirmation\n'
    printf '  Arrows navigate, SPACE toggles, ENTER activates,\n'
    printf '  ENTER twice confirms moving to the next selection stage.\n'
    printf '  B goes back, Q quits.\n'
    printf '\n'
}

# Show module metadata (from info.txt) without executing anything.
show_help() {
    local id=$1
    local idx=$((id - 1))
    local dir=${MENU_DIRS[idx]:-}
    local cat=${MENU_CATS[idx]:-}
    local cat_label="INSTALL"
    [[ $cat == "config" ]] && cat_label="CONFIGURE"

    if [[ -z $dir || ! -d $dir || -L $dir ]]; then
        ui_error "Module ${id} is no longer available."
        return 1
    fi
    if [[ -L ${dir}/info.txt || ! -r ${dir}/info.txt ]]; then
        ui_error "Module ${id} has no readable info.txt."
        return 1
    fi
    if ! module_read_info "${dir}/info.txt"; then
        ui_error "Module ${id} metadata is empty or malformed."
        return 1
    fi

    printf '\n'
    ui_line '-'
    ui_cyan "HELP - Module [${id}]"
    ui_line '-'
    printf 'Name: %s\n' "$MODULE_INFO_NAME"
    printf 'Category: %s\n' "$cat_label"
    printf 'Description:\n'
    if [[ -n $MODULE_INFO_DESC ]]; then
        printf '%s\n' "$MODULE_INFO_DESC"
    else
        printf '  (no description provided)\n'
    fi
    ui_line '-'
    printf '\n'
    ui_info "Help only displays metadata; the module is not executed."
    printf '\n'
    return 0
}

# ---------------------------------------------------------------------------
# Selection state
# ---------------------------------------------------------------------------

# Set a notice shown at the top of the menu until the next key press.
menu_set_notice() {
    MENU_NOTICE=${1:-}
    MENU_NOTICE_LEVEL=${2:-success}
}

menu_state_init() {
    MENU_STAGE="install"
    MENU_INSTALL_CURSOR=0
    MENU_CONFIG_CURSOR=0
    MENU_REVIEW_CURSOR=0
    MENU_MESSAGE=""
    MENU_CONFIRM_STAGE=""
    MENU_RESULT_IDS=()
    MENU_INSTALL_SELECTED=()
    MENU_CONFIG_SELECTED=()

    local i
    for (( i = 0; i < INSTALL_VALID_COUNT; i++ )); do
        MENU_INSTALL_SELECTED+=(0)
    done
    for (( i = 0; i < CONFIG_VALID_COUNT; i++ )); do
        MENU_CONFIG_SELECTED+=(0)
    done
}

# Print the number of selected modules for install, config or total.
menu_selected_count() {
    local stage=$1 count=0 i
    case $stage in
        install)
            for (( i = 0; i < INSTALL_VALID_COUNT; i++ )); do
                [[ ${MENU_INSTALL_SELECTED[i]:-0} == 1 ]] && count=$((count + 1))
            done
            ;;
        config)
            for (( i = 0; i < CONFIG_VALID_COUNT; i++ )); do
                [[ ${MENU_CONFIG_SELECTED[i]:-0} == 1 ]] && count=$((count + 1))
            done
            ;;
        total)
            local install_count config_count
            install_count=$(menu_selected_count install)
            config_count=$(menu_selected_count config)
            count=$((install_count + config_count))
            ;;
    esac
    printf '%s' "$count"
}

menu_toggle_selection() {
    local stage=$1 idx=$2
    case $stage in
        install)
            (( idx >= 0 && idx < INSTALL_VALID_COUNT )) || return 0
            if [[ ${MENU_INSTALL_SELECTED[idx]:-0} == 1 ]]; then
                MENU_INSTALL_SELECTED[idx]=0
            else
                MENU_INSTALL_SELECTED[idx]=1
            fi
            ;;
        config)
            (( idx >= 0 && idx < CONFIG_VALID_COUNT )) || return 0
            if [[ ${MENU_CONFIG_SELECTED[idx]:-0} == 1 ]]; then
                MENU_CONFIG_SELECTED[idx]=0
            else
                MENU_CONFIG_SELECTED[idx]=1
            fi
            ;;
    esac
    return 0
}

menu_move_cursor() {
    local direction=$1 cursor count
    case $MENU_STAGE in
        install) cursor=$MENU_INSTALL_CURSOR; count=$INSTALL_VALID_COUNT ;;
        config) cursor=$MENU_CONFIG_CURSOR; count=$CONFIG_VALID_COUNT ;;
        review) cursor=$MENU_REVIEW_CURSOR; count=${#MENU_REVIEW_ACTIONS[@]} ;;
        *) return 0 ;;
    esac
    if (( count <= 0 )); then
        return 0
    fi
    if [[ $direction == "up" ]]; then
        cursor=$((cursor - 1))
        (( cursor < 0 )) && cursor=$((count - 1))
    else
        cursor=$((cursor + 1))
        (( cursor >= count )) && cursor=0
    fi
    case $MENU_STAGE in
        install) MENU_INSTALL_CURSOR=$cursor ;;
        config) MENU_CONFIG_CURSOR=$cursor ;;
        review) MENU_REVIEW_CURSOR=$cursor ;;
    esac
    return 0
}

# Build execution IDs in deterministic discovery order: install first, then config.
menu_build_result_ids() {
    MENU_RESULT_IDS=()
    local i
    for (( i = 0; i < INSTALL_VALID_COUNT; i++ )); do
        if [[ ${MENU_INSTALL_SELECTED[i]:-0} == 1 ]]; then
            MENU_RESULT_IDS+=("$((i + 1))")
        fi
    done
    for (( i = 0; i < CONFIG_VALID_COUNT; i++ )); do
        if [[ ${MENU_CONFIG_SELECTED[i]:-0} == 1 ]]; then
            MENU_RESULT_IDS+=("$((INSTALL_VALID_COUNT + i + 1))")
        fi
    done
    return 0
}

# ---------------------------------------------------------------------------
# Rendering
# ---------------------------------------------------------------------------

_menu_center() {
    local text=$1 width=${2:-50} pad
    pad=$(( (width - ${#text}) / 2 ))
    (( pad < 0 )) && pad=0
    printf '%*s%s\n' "$pad" "" "$text"
}

_menu_print_notice() {
    [[ -n ${MENU_NOTICE:-} ]] || return 0
    printf '\n'
    printf '      '
    if [[ ${MENU_NOTICE_LEVEL:-success} == "warn" ]]; then
        ui_red "[!] $MENU_NOTICE"
    else
        ui_green "[SUCCESS] $MENU_NOTICE"
    fi
    printf '\n'
}

_menu_header() {
    local title=$1
    _menu_center "RabbitBoot"
    _menu_center "Linux Server Bootstrap"
    _menu_print_notice
    printf '\n'
    _menu_center "$title"
    printf '\n'
}

_menu_print_message() {
    if [[ -n ${MENU_MESSAGE:-} ]]; then
        printf '\n'
        printf '      %s\n' "$MENU_MESSAGE"
    fi
}

menu_render_install() {
    local i marker state selected_count
    _menu_header "Software Installation"
    if (( INSTALL_VALID_COUNT == 0 )); then
        printf '        (No installation modules available)\n'
    else
        for (( i = 0; i < INSTALL_VALID_COUNT; i++ )); do
            marker=" "
            (( MENU_INSTALL_CURSOR == i )) && marker=">"
            state=" "
            [[ ${MENU_INSTALL_SELECTED[i]:-0} == 1 ]] && state="x"
            printf '      %s [%s] ' "$marker" "$state"
            if [[ $state == "x" ]]; then
                ui_blue "${INSTALL_MODULE_NAMES[i]:-}"
            else
                printf '%s' "${INSTALL_MODULE_NAMES[i]:-}"
            fi
            printf '\n'
        done
    fi
    printf '\n'
    ui_line '-' 50
    printf '\n'
    printf '      \xe2\x86\x91 \xe2\x86\x93 Navigate\n'
    printf '      SPACE Select / Deselect\n'
    printf '      ENTER Continue\n'
    printf '      Q     Quit\n'
    printf '\n'
    selected_count=$(menu_selected_count install)
    printf '      Selected: %s\n' "$selected_count"
    _menu_print_message
}

menu_render_config() {
    local i marker state selected_count
    _menu_header "System Configuration"
    if (( CONFIG_VALID_COUNT == 0 )); then
        printf '        (No configuration modules available)\n'
    else
        for (( i = 0; i < CONFIG_VALID_COUNT; i++ )); do
            marker=" "
            (( MENU_CONFIG_CURSOR == i )) && marker=">"
            state=" "
            [[ ${MENU_CONFIG_SELECTED[i]:-0} == 1 ]] && state="x"
            printf '      %s [%s] ' "$marker" "$state"
            if [[ $state == "x" ]]; then
                ui_blue "${CONFIG_MODULE_NAMES[i]:-}"
            else
                printf '%s' "${CONFIG_MODULE_NAMES[i]:-}"
            fi
            printf '\n'
        done
    fi
    printf '\n'
    ui_line '-' 50
    printf '\n'
    printf '      \xe2\x86\x91 \xe2\x86\x93 Navigate\n'
    printf '      SPACE Select / Deselect\n'
    printf '      ENTER Continue\n'
    printf '      B     Back\n'
    printf '      Q     Quit\n'
    printf '\n'
    selected_count=$(menu_selected_count config)
    printf '      Selected: %s\n' "$selected_count"
    _menu_print_message
}

menu_render_review() {
    local i marker any selected_count
    _menu_header "Final Confirmation"

    printf '      Software Installation\n\n'
    any=0
    for (( i = 0; i < INSTALL_VALID_COUNT; i++ )); do
        if [[ ${MENU_INSTALL_SELECTED[i]:-0} == 1 ]]; then
            printf '        [x] '
            ui_blue "${INSTALL_MODULE_NAMES[i]:-}"
            printf '\n'
            any=1
        fi
    done
    (( any == 0 )) && printf '        (none selected)\n'

    printf '\n'
    printf '      System Configuration\n\n'
    any=0
    for (( i = 0; i < CONFIG_VALID_COUNT; i++ )); do
        if [[ ${MENU_CONFIG_SELECTED[i]:-0} == 1 ]]; then
            printf '        [x] '
            ui_blue "${CONFIG_MODULE_NAMES[i]:-}"
            printf '\n'
            any=1
        fi
    done
    (( any == 0 )) && printf '        (none selected)\n'

    printf '\n'
    ui_line '-' 50
    printf '\n'
    selected_count=$(menu_selected_count total)
    printf '      Selected Modules: %s\n' "$selected_count"
    if (( selected_count == 0 )); then
        printf '      No modules selected. Select at least one module to execute.\n'
    fi
    printf '\n'

    for i in "${!MENU_REVIEW_ACTIONS[@]}"; do
        marker=" "
        (( MENU_REVIEW_CURSOR == i )) && marker=">"
        printf '      %s %s\n' "$marker" "${MENU_REVIEW_ACTIONS[i]}"
    done

    printf '\n'
    printf '      \xe2\x86\x91 \xe2\x86\x93 Navigate\n'
    printf '      ENTER Confirm Selection\n'
    printf '      B     Back\n'
    printf '      Q     Quit\n'
    _menu_print_message
}

menu_render_current() {
    case $MENU_STAGE in
        install) menu_render_install ;;
        config) menu_render_config ;;
        review) menu_render_review ;;
        *) menu_render_install ;;
    esac
}

# Backwards-compatible alias used by existing tests.
menu_render() {
    menu_render_current
}

# ---------------------------------------------------------------------------
# Input handling
# ---------------------------------------------------------------------------

# Decode one key from the terminal. Sets MENU_KEY to a logical key name.
menu_read_key() {
    local key rest code
    MENU_KEY=""
    if ! IFS= read -rsn1 key; then
        MENU_KEY="EOF"
        return 0
    fi

    if [[ $key == $'\e' ]]; then
        if ! IFS= read -rsn1 -t 0.05 rest; then
            MENU_KEY="ESC"
            return 0
        fi
        if [[ $rest == '[' || $rest == 'O' ]]; then
            if ! IFS= read -rsn1 -t 0.05 code; then
                MENU_KEY="ESC"
                return 0
            fi
            if [[ $rest == '[' && $code != [A-Za-z] && $code != '~' ]]; then
                # Consume the remaining bytes of a multi-byte CSI sequence.
                while [[ $code != [@-~] ]]; do
                    if ! IFS= read -rsn1 -t 0.05 code; then
                        break
                    fi
                done
                MENU_KEY="UNKNOWN"
                return 0
            fi
            case $code in
                A) MENU_KEY="UP" ;;
                B) MENU_KEY="DOWN" ;;
                *) MENU_KEY="UNKNOWN" ;;
            esac
        else
            MENU_KEY="UNKNOWN"
        fi
        return 0
    fi

    menu_decode_key "$key"
    return 0
}

# Map a single character (as returned by read) to a logical key name.
menu_decode_key() {
    local key=$1
    case $key in
        ' ') MENU_KEY="SPACE" ;;
        ''|$'\r'|$'\n') MENU_KEY="ENTER" ;;
        b|B) MENU_KEY="BACK" ;;
        q|Q) MENU_KEY="QUIT" ;;
        *) MENU_KEY="UNKNOWN" ;;
    esac
}

# Apply a logical key to the menu state.
# Returns 0 to continue, 1 to quit, 2 to confirm and execute.
menu_handle_key() {
    local key=$1
    MENU_MESSAGE=""
    MENU_NOTICE=""
    if [[ $key != "ENTER" ]]; then
        MENU_CONFIRM_STAGE=""
    fi

    case $key in
        UP)
            menu_move_cursor up
            return 0
            ;;
        DOWN)
            menu_move_cursor down
            return 0
            ;;
        SPACE)
            case $MENU_STAGE in
                install) menu_toggle_selection install "$MENU_INSTALL_CURSOR" ;;
                config) menu_toggle_selection config "$MENU_CONFIG_CURSOR" ;;
            esac
            return 0
            ;;
        ENTER)
            case $MENU_STAGE in
                install)
                    if [[ ${MENU_CONFIRM_STAGE:-} == "install" ]]; then
                        MENU_CONFIRM_STAGE=""
                        MENU_STAGE="config"
                        return 0
                    fi
                    MENU_CONFIRM_STAGE="install"
                    MENU_MESSAGE="Press ENTER again to continue to System Configuration."
                    return 0
                    ;;
                config)
                    if [[ ${MENU_CONFIRM_STAGE:-} == "config" ]]; then
                        MENU_CONFIRM_STAGE=""
                        MENU_STAGE="review"
                        MENU_REVIEW_CURSOR=0
                        return 0
                    fi
                    MENU_CONFIRM_STAGE="config"
                    MENU_MESSAGE="Press ENTER again to continue to Final Confirmation."
                    return 0
                    ;;
                review)
                    case $MENU_REVIEW_CURSOR in
                        0)
                            if (( $(menu_selected_count total) == 0 )); then
                                MENU_MESSAGE="No modules selected. Select at least one module to execute."
                                return 0
                            fi
                            menu_build_result_ids
                            return 2
                            ;;
                        1)
                            MENU_STAGE="config"
                            return 0
                            ;;
                        2)
                            MENU_STAGE="install"
                            return 0
                            ;;
                        3)
                            menu_state_init
                            MENU_MESSAGE="Selection cancelled. No modules were executed."
                            return 0
                            ;;
                        *)
                            return 0
                            ;;
                    esac
                    ;;
            esac
            ;;
        BACK)
            case $MENU_STAGE in
                config) MENU_STAGE="install" ;;
                review) MENU_STAGE="config" ;;
            esac
            return 0
            ;;
        QUIT)
            return 1
            ;;
    esac
    return 0
}

# ---------------------------------------------------------------------------
# Terminal control and main menu loop
# ---------------------------------------------------------------------------

menu_terminal_enter() {
    MENU_TERM_SAVED=""
    MENU_TERM_ACTIVE=0
    if [[ ! -t 0 || ! -t 1 ]]; then
        return 1
    fi
    MENU_TERM_SAVED=$(stty -g 2>/dev/null) || {
        MENU_TERM_SAVED=""
        return 1
    }
    if ! stty -echo -icanon min 1 time 0 2>/dev/null; then
        stty "$MENU_TERM_SAVED" 2>/dev/null || true
        MENU_TERM_SAVED=""
        return 1
    fi
    MENU_TERM_ACTIVE=1
    # Alternate screen, hidden cursor, cleared screen.
    printf '\033[?1049h\033[?25l\033[2J\033[H'
    return 0
}

# Idempotent terminal restore; also called from cleanup on signals.
menu_restore_terminal() {
    if (( ${MENU_TERM_ACTIVE:-0} == 1 )); then
        printf '\033[?1049l\033[?25h'
        MENU_TERM_ACTIVE=0
    fi
    if [[ -n ${MENU_TERM_SAVED:-} ]]; then
        stty "$MENU_TERM_SAVED" 2>/dev/null || true
        MENU_TERM_SAVED=""
    fi
    return 0
}

# Run the full selection workflow.
# Returns 0 when the user confirms (MENU_RESULT_IDS is set), 1 on quit,
# 3 when no interactive terminal is available.
menu_run() {
    if [[ ! -t 0 || ! -t 1 ]]; then
        printf 'RabbitBoot: an interactive terminal is required.\n' >&2
        return 3
    fi

    menu_build_map
    menu_state_init
    if ! menu_terminal_enter; then
        printf 'RabbitBoot: unable to initialize the interactive terminal.\n' >&2
        return 3
    fi

    local outcome="quit" rc
    while :; do
        printf '\033[H\033[2J'
        menu_render_current
        menu_read_key

        case $MENU_KEY in
            EOF)
                log_info "Input stream closed (EOF); exiting."
                outcome="quit"
                break
                ;;
            ESC|UNKNOWN)
                MENU_CONFIRM_STAGE=""
                MENU_MESSAGE=""
                continue
                ;;
        esac

        rc=0
        menu_handle_key "$MENU_KEY" || rc=$?
        case $rc in
            0) ;;
            1)
                outcome="quit"
                break
                ;;
            2)
                outcome="confirm"
                break
                ;;
            *)
                outcome="quit"
                break
                ;;
        esac
    done

    menu_restore_terminal
    [[ $outcome == "confirm" ]]
}
