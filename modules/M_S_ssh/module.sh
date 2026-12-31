#!/usr/bin/env bash
# M_S_ssh - Install the OpenSSH Server package.
# Installation only: does not configure, enable, start, restart, or reload SSH.
# SSH configuration and hardening belong to the separate C_S_ssh module.

set -u
set -o pipefail

MODULE_SOURCE=${BASH_SOURCE[0]}
case $MODULE_SOURCE in
    */*) MODULE_DIR=${MODULE_SOURCE%/*} ;;
    *) MODULE_DIR=. ;;
esac
MODULE_DIR=$(cd -- "$MODULE_DIR" >/dev/null 2>&1 && pwd -P) || MODULE_DIR=""

SSH_PACKAGE_MANAGER=""
SSH_PACKAGE=""
SSH_PM_CMD=""
SSH_QUERY_CMD=""
SSH_PACKAGE_STATE=""

ssh_info() {
    printf 'M_S_ssh: %s\n' "$*"
}

ssh_error() {
    printf 'M_S_ssh: ERROR: %s\n' "$*" >&2
}

# Report the standardized module outcome to Core when a result file is provided.
report_result() {
    local status=$1 action=${2:-} reason=${3:-}
    local file=${RABBITBOOT_RESULT_FILE:-}
    [[ -n $file ]] || return 0

    {
        printf 'status=%s\n' "$status"
        if [[ -n $action ]]; then
            printf 'action=%s\n' "$action"
        fi
        if [[ -n $reason ]]; then
            printf 'reason=%s\n' "$reason"
        fi
    } > "$file" || {
        ssh_error "Unable to write module result file."
        return 1
    }
    return 0
}

require_root() {
    if (( EUID != 0 )); then
        ssh_error "Root privileges are required. Run RabbitBoot with sudo."
        return 1
    fi
    return 0
}

load_core_detection() {
    local root=${RABBITBOOT_ROOT:-}
    if [[ -z $root ]]; then
        local parent=${MODULE_DIR%/*}
        parent=${parent%/*}
        root=$(cd -- "$parent" >/dev/null 2>&1 && pwd -P) || {
            ssh_error "Unable to resolve the RabbitBoot project root."
            return 1
        }
    fi

    local core_file
    for core_file in "${root}/core/system_info.sh" "${root}/core/package_manager.sh"; do
        if [[ ! -r $core_file ]]; then
            ssh_error "Core library not found: ${core_file}"
            return 1
        fi
        # shellcheck source=/dev/null
        source "$core_file" || {
            ssh_error "Failed to load core library: ${core_file}"
            return 1
        }
    done

    local fn
    for fn in system_info_collect package_manager_supported \
        package_manager_query_command package_manager_install_command \
        package_manager_package_available package_manager_query_state \
        package_manager_install; do
        if ! declare -F "$fn" >/dev/null 2>&1; then
            ssh_error "Core libraries do not provide ${fn}()."
            return 1
        fi
    done
    return 0
}

detect_package_manager() {
    # Reuse the existing Core detection interface (fresh process per module run).
    if ! system_info_collect; then
        ssh_error "System information collection failed."
        return 1
    fi
    SSH_PACKAGE_MANAGER=${SYS_PACKAGE_MANAGER:-Unknown}
    return 0
}

resolve_package_spec() {
    SSH_PACKAGE=""
    SSH_PM_CMD=""
    SSH_QUERY_CMD=""

    if ! package_manager_supported "$SSH_PACKAGE_MANAGER"; then
        if [[ -z $SSH_PACKAGE_MANAGER || $SSH_PACKAGE_MANAGER == "Unknown" ]]; then
            ssh_error "Unable to detect a supported package manager (detected: '${SSH_PACKAGE_MANAGER:-empty}')."
        else
            ssh_error "Unsupported package manager: '${SSH_PACKAGE_MANAGER}'."
        fi
        ssh_error "Supported package managers: $(package_manager_supported_names)."
        return 1
    fi

    case $SSH_PACKAGE_MANAGER in
        APT|DNF|YUM)
            SSH_PACKAGE="openssh-server"
            ;;
        Pacman|Zypper)
            SSH_PACKAGE="openssh"
            ;;
    esac

    SSH_PM_CMD=$(package_manager_install_command "$SSH_PACKAGE_MANAGER") || {
        ssh_error "No installation command available for package manager '${SSH_PACKAGE_MANAGER}'."
        return 1
    }
    SSH_QUERY_CMD=$(package_manager_query_command "$SSH_PACKAGE_MANAGER") || {
        ssh_error "No package-state query available for package manager '${SSH_PACKAGE_MANAGER}'."
        return 1
    }
    return 0
}

require_command() {
    local cmd=$1
    if ! command -v "$cmd" >/dev/null 2>&1; then
        ssh_error "Required command not found: ${cmd}"
        return 1
    fi
    return 0
}

query_package_state() {
    SSH_PACKAGE_STATE=""
    if ! package_manager_query_state "$SSH_PACKAGE_MANAGER" "$SSH_PACKAGE"; then
        return 1
    fi
    SSH_PACKAGE_STATE=$PACKAGE_MANAGER_PACKAGE_STATE
    [[ -n $SSH_PACKAGE_STATE ]]
}

verify_sshd_executable() {
    if ! require_command sshd; then
        ssh_error "Required SSH server executable not found: sshd"
        return 1
    fi
    return 0
}

report_install_blocked() {
    case ${PACKAGE_MANAGER_SERVICE_SUPPRESSION:-} in
        existing-policy-rc.d)
            ssh_error "Service auto-start suppression unavailable: an existing policy-rc.d was not modified; installation aborted."
            ;;
        unsupported)
            ssh_error "Service auto-start suppression is not supported safely for ${SSH_PACKAGE_MANAGER}; installation aborted."
            ;;
        *)
            ssh_error "Unable to establish temporary service auto-start suppression; installation aborted."
            ;;
    esac
    report_result failed "" "Service auto-start suppression unavailable."
    return 1
}

main() {
    if ! require_root; then
        report_result failed "" "Root privileges are required."
        return 1
    fi
    if ! load_core_detection; then
        report_result failed "" "Core libraries could not be loaded."
        return 1
    fi
    if ! detect_package_manager; then
        report_result failed "" "System information collection failed."
        return 1
    fi
    if ! resolve_package_spec; then
        report_result failed "" "Unsupported or undetected package manager."
        return 1
    fi

    ssh_info "Detected package manager: ${SSH_PACKAGE_MANAGER} (package: ${SSH_PACKAGE})."

    if ! require_command "$SSH_QUERY_CMD"; then
        report_result failed "" "Required package query command is unavailable."
        return 1
    fi
    if ! query_package_state; then
        ssh_error "Unable to verify package state for ${SSH_PACKAGE}."
        report_result failed "" "Package state could not be verified."
        return 1
    fi

    if [[ $SSH_PACKAGE_STATE == "installed" ]]; then
        if ! verify_sshd_executable; then
            report_result failed "" "Installed package verification failed."
            return 1
        fi
        ssh_info "${SSH_PACKAGE} is already installed. No installation performed."
        if ! report_result already_installed "No installation required."; then
            return 1
        fi
        return 0
    fi

    local avail_rc=0
    package_manager_package_available "$SSH_PACKAGE_MANAGER" "$SSH_PACKAGE" || avail_rc=$?
    if (( avail_rc == 1 )); then
        ssh_error "Required package unavailable for ${SSH_PACKAGE} (${SSH_PACKAGE_MANAGER}): ${SSH_PACKAGE}."
        report_result failed "" "Required package unavailable."
        return 1
    elif (( avail_rc != 0 )); then
        ssh_error "Unable to verify package availability for ${SSH_PACKAGE}."
        report_result failed "" "Package availability could not be verified."
        return 1
    fi

    if ! require_command "$SSH_PM_CMD"; then
        report_result failed "" "Required package installation command is unavailable."
        return 1
    fi
    ssh_info "${SSH_PACKAGE} is not installed. Installing with ${SSH_PACKAGE_MANAGER}..."
    local rc=0
    package_manager_install "$SSH_PACKAGE_MANAGER" "$SSH_PACKAGE" || rc=$?
    if (( rc == 3 )); then
        report_install_blocked
        return 1
    fi
    if (( rc != 0 )); then
        ssh_error "Package installation failed (${SSH_PACKAGE_MANAGER} exit code ${rc})."
        report_result failed "" "Package installation failed."
        return 1
    fi

    ssh_info "Package installation command completed; verifying installed package and executable..."
    if ! query_package_state; then
        ssh_error "Installation verification failed: unable to verify package state for ${SSH_PACKAGE}."
        report_result failed "" "Package installation could not be verified."
        return 1
    fi
    if [[ $SSH_PACKAGE_STATE != "installed" ]]; then
        ssh_error "Installation verification failed: ${SSH_PACKAGE} is not installed."
        report_result failed "" "Package installation could not be verified."
        return 1
    fi
    if ! verify_sshd_executable; then
        report_result failed "" "Installed executable could not be verified."
        return 1
    fi

    ssh_info "${SSH_PACKAGE} was installed successfully and verified."
    if ! report_result installed "Package installation completed."; then
        return 1
    fi
    return 0
}

if [[ $MODULE_SOURCE == "$0" ]]; then
    main "$@"
    exit $?
fi
