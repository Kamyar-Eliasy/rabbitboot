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
    for name in ui logger system_info connectivity module_discovery module_executor menu validator cleanup; do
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

rabbitboot_prompt_loop() {
    local input=""
    while :; do
        menu_render
        input=""
        if ! IFS= read -r -p "Select an option: " input; then
            printf '\n'
            log_info "Input stream closed (EOF); exiting."
            break
        fi

        if ! parse_selection "$input"; then
            ui_error "$SELECTION_ERROR"
            log_warning "Invalid selection rejected: ${SELECTION_ERROR}"
            printf '\n'
            continue
        fi

        case $SELECTION_MODE in
            exit)
                log_info "User selected exit."
                break
                ;;
            help)
                log_info "Help requested for module ID ${SELECTION_HELP_ID}."
                show_help "$SELECTION_HELP_ID" || true
                ;;
            run)
                log_info "User selected modules: ${SELECTION_IDS[*]}"
                execute_module_list "${SELECTION_IDS[@]}" || true
                log_info "Returned to main menu after module execution."
                ;;
            *)
                ui_error "Unexpected selection state."
                log_error "Unexpected selection mode: ${SELECTION_MODE}"
                ;;
        esac
    done
}

rabbitboot_main() {
    ui_init
    trap 'handle_signal INT' INT
    trap 'handle_signal TERM' TERM

    logger_init "$RABBITBOOT_ROOT" || true
    log_info "RabbitBoot starting (user=$(id -un 2>/dev/null || printf '%s' unknown), pid=$$, root=${RABBITBOOT_ROOT})."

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

    # 8. Usage instructions.
    menu_usage

    # 9. Main menu loop. Startup sequence is never repeated.
    rabbitboot_prompt_loop

    cleanup_run
    return 0
}

rabbitboot_main
