#!/usr/bin/env bash
# shellcheck disable=SC2034
# menu.sh - Dynamic menu generation and safe selection parsing.
# No eval is used anywhere; input is validated with regex and arrays only.

[[ -n ${_RABBITBOOT_MENU_LOADED:-} ]] && return 0
_RABBITBOOT_MENU_LOADED=1

MENU_DIRS=()
MENU_NAMES=()
MENU_CATS=()
# shellcheck disable=SC2034
MENU_COUNT=0

ui_banner() {
    local width=50
    ui_line '=' "$width"
    printf '%*s%s\n' 18 "" "RabbitBoot"
    printf '%*s%s\n' 10 "" "Linux Server Management"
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

menu_render() {
    menu_build_map
    local width=50 id=1 i
    printf '\n'
    ui_line '=' "$width"
    printf '%*s%s\n' 18 "" "MAIN MENU"
    ui_line '=' "$width"
    printf '\n'

    printf '[ INSTALL ]\n\n'
    if (( INSTALL_VALID_COUNT == 0 )); then
        ui_warn "  (No valid INSTALL modules available)"
    else
        for i in "${!INSTALL_MODULE_NAMES[@]}"; do
            printf ' [%d] %s\n' "$id" "${INSTALL_MODULE_NAMES[i]}"
            id=$((id + 1))
        done
    fi
    printf '\n'

    printf '[ CONFIGURE ]\n\n'
    if (( CONFIG_VALID_COUNT == 0 )); then
        ui_warn "  (No valid CONFIGURE modules available)"
    else
        for i in "${!CONFIG_MODULE_NAMES[@]}"; do
            printf ' [%d] %s\n' "$id" "${CONFIG_MODULE_NAMES[i]}"
            id=$((id + 1))
        done
    fi
    printf '\n'
    ui_line '-'
    printf ' [0] Exit\n'
    ui_line '=' "$width"
    printf '\n'
}

menu_usage() {
    printf 'USAGE\n'
    ui_line '-'
    printf '  1          Run module 1\n'
    printf '  1.2.3      Run modules 1, 2 and 3 in order\n'
    printf '  1_help     Show module description (never runs it)\n'
    printf '  0          Exit RabbitBoot\n'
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
