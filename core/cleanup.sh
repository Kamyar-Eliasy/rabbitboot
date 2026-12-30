#!/usr/bin/env bash
# cleanup.sh - Idempotent shutdown, ephemeral temp cleanup and signal handling.

[[ -n ${_RABBITBOOT_CLEANUP_LOADED:-} ]] && return 0
_RABBITBOOT_CLEANUP_LOADED=1

CLEANUP_DONE=0

cleanup_run() {
    if (( CLEANUP_DONE )); then
        return 0
    fi
    CLEANUP_DONE=1

    # Restore the terminal if an interactive menu was active when interrupted.
    if declare -F menu_restore_terminal >/dev/null 2>&1; then
        menu_restore_terminal || true
    fi

    stop_spinner 2>/dev/null || true

    # Remove ephemeral helper files only. Protected module output files under
    # tmp/module-run.*/ are intentionally kept as diagnostic references and are
    # created with mode 0600 inside a 0700 directory.
    local f
    for f in "${RABBITBOOT_ROOT:-/nonexistent}"/tmp/.rabbitboot-*.tmp; do
        if [[ -e $f && ! -L $f ]]; then
            rm -f -- "$f" 2>/dev/null || true
        fi
    done

    log_info "RabbitBoot shutdown complete."
}

# Signal handler used by main.sh traps.
handle_signal() {
    local sig=$1
    stop_spinner 2>/dev/null || true
    log_warning "Received SIG${sig}; interrupted. Cleaning up and exiting."
    trap - INT TERM
    cleanup_run
    case $sig in
        INT) exit 130 ;;
        TERM) exit 143 ;;
        *) exit 1 ;;
    esac
}
