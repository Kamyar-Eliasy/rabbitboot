#!/usr/bin/env bash
# RabbitBoot - Modular Linux server bootstrap and management framework.
# Entry point: resolves root, loads core, runs startup sequence, main menu loop.

# Intentionally no global `set -e`: expected command failures must not crash the app.
set -u
set -o pipefail

# Modules may modify the host system, so refuse to start without root privileges.
if (( EUID != 0 )); then
    printf 'RabbitBoot: root privileges are required. Run with: sudo %s\n' "$0" >&2
    exit 1
fi

# Resolve project root independently of the current working directory.
_rabbitboot_resolve_root() {
    local src=${BASH_SOURCE[0]} resolved dir
    resolved=$(readlink -f -- "$src" 2>/dev/null) || resolved=$src
    dir=$(cd -- "$(dirname -- "$resolved")" >/dev/null 2>&1 && pwd -P) || return 1
    printf '%s' "$dir"
}

RABBITBOOT_ROOT=$(_rabbitboot_resolve_root) || {
    printf 'RabbitBoot: unable to resolve project root.\n' >&2
    exit 1
}
export RABBITBOOT_ROOT

# Load core modules (each defines functions and globals only).
_rabbitboot_load_core() {
    local name file
    for name in ui logger system_info package_manager connectivity module_discovery module_executor menu validator cleanup; do
        file="${RABBITBOOT_ROOT}/core/${name}.sh"
        if [[ ! -r $file ]]; then
            printf 'RabbitBoot: missing core file: %s\n' "$file" >&2
            exit 1
        fi
        # shellcheck source=/dev/null
        source "$file" || {
            printf 'RabbitBoot: failed to load core file: %s\n' "$file" >&2
            exit 1
        }
    done
}

_rabbitboot_load_core

TMP_DIR="${RABBITBOOT_ROOT}/tmp"
MODULES_DIR="${RABBITBOOT_ROOT}/modules"
export TMP_DIR MODULES_DIR

rabbitboot_log_security_notice() {
    if [[ $LOG_SECURITY_OK -eq 1 ]]; then
        return 0
    fi
    ui_warn "LOG SECURITY NOTICE: ${LOG_SECURITY_WARNING:-Log security requirements are not guaranteed.}"
    if [[ -n ${LOG_FILE:-} ]]; then
        ui_warn "The session log is still being written for usability, but root-only write"
        ui_warn "protection and root ownership are NOT guaranteed. Run as root to meet them."
    else
        ui_warn "File logging is unavailable for this session."
    fi
}

# Wait for an explicit user confirmation during the startup sequence.
# Returns 0 on Enter/yes, 1 on Q/no or EOF.
rabbitboot_confirm() {
    local prompt=$1 input
    while :; do
        printf '%s [Enter to continue, Q to quit]: ' "$prompt"
        if ! IFS= read -r input; then
            printf '\n'
            log_info "Input stream closed during confirmation; exiting."
            return 1
        fi
        input=${input//[[:space:]]/}
        case ${input,,} in
            ''|y|yes) return 0 ;;
            q|quit|n|no) return 1 ;;
            *) ui_warn "Please press ENTER to continue or Q to quit." ;;
        esac
    done
}

rabbitboot_prompt_loop() {
    local rc
    while :; do
        rc=0
        menu_run || rc=$?
        if (( rc == 0 )); then
            log_info "User selected modules: ${MENU_RESULT_IDS[*]}"
            execute_module_list "${MENU_RESULT_IDS[@]}" || true
            if (( MODULE_FAILURES == 0 )); then
                menu_set_notice "All selected modules completed successfully." "success"
            else
                menu_set_notice "Completed with ${MODULE_FAILURES} failed module(s)." "warn"
            fi
            log_info "Returned to main menu after module execution."
            continue
        fi
        if (( rc == 3 )); then
            ui_error "RabbitBoot requires an interactive terminal."
            log_warning "Interactive terminal unavailable."
        else
            log_info "User selected exit."
        fi
        break
    done
}

rabbitboot_main() {
    ui_init
    trap 'handle_signal INT' INT
    trap 'handle_signal TERM' TERM

    logger_init "$RABBITBOOT_ROOT" || true
    log_info "RabbitBoot starting (user=$(id -un 2>/dev/null || printf '%s' unknown), pid=$$, root=${RABBITBOOT_ROOT})."

    # The interactive startup confirmations and menu require a terminal.
    if [[ ! -t 0 || ! -t 1 ]]; then
        printf 'RabbitBoot: an interactive terminal is required.\n' >&2
        log_warning "Non-interactive terminal detected; exiting."
        cleanup_run
        return 1
    fi

    # 3. Startup banner
    ui_banner
    if [[ -n ${LOG_FILE:-} ]]; then
        printf 'Log file: %s\n' "$LOG_FILE"
    else
        ui_warn "File logging is not available for this session."
    fi
    rabbitboot_log_security_notice
    log_info "Startup banner displayed."

    # 4. Collect and display system information (once per session).
    printf '\n'
    ui_cyan "Collecting system information..."
    start_spinner "Collecting system information"
    system_info_collect
    stop_spinner
    system_info_display
    system_info_log
    printf '\n'

    # Confirm system information before continuing to module discovery.
    if ! rabbitboot_confirm "System information ready. Continue to module discovery?"; then
        log_info "User exited at system information confirmation."
        cleanup_run
        return 0
    fi
    log_info "System information confirmed by user."
    printf '\n'

    # 5-6. Discover and validate modules, then display results.
    ui_cyan "Discovering modules..."
    start_spinner "Discovering modules"
    module_discover || true
    stop_spinner
    module_discovery_display
    printf '\n'

    # 7. Internet connectivity (blocks until confirmed or user exits).
    if ! connectivity_ensure; then
        log_info "Exiting from connectivity prompt."
        cleanup_run
        return 0
    fi
    printf '\n'

    # Confirm connectivity result before opening the main menu.
    if ! rabbitboot_confirm "Internet connectivity confirmed. Open the main menu?"; then
        log_info "User exited at connectivity confirmation."
        cleanup_run
        return 0
    fi
    log_info "Connectivity confirmed by user; opening main menu."
    printf '\n'

    # 8. Usage instructions.
    menu_usage

    # 9. Main menu loop. Startup sequence is never repeated.
    rabbitboot_prompt_loop

    cleanup_run
    return 0
}

rabbitboot_main
