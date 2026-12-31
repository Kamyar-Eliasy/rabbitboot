#!/usr/bin/env bash
# M_S_fail2ban - Install the Fail2ban package.
# Installation only: does not configure, enable, start, restart, or reload services.

set -u
set -o pipefail

MODULE_SOURCE=${BASH_SOURCE[0]}
case $MODULE_SOURCE in
    */*) MODULE_DIR=${MODULE_SOURCE%/*} ;;
    *) MODULE_DIR=. ;;
esac
MODULE_DIR=$(cd -- "$MODULE_DIR" >/dev/null 2>&1 && pwd -P) || MODULE_DIR=""

PM=""
PACKAGE=""
PM_CMD=""
QUERY_CMD=""

fail2ban_info() { printf 'M_S_fail2ban: %s\n' "$*"; }
fail2ban_warn() { printf 'M_S_fail2ban: WARNING: %s\n' "$*" >&2; }
fail2ban_error() { printf 'M_S_fail2ban: ERROR: %s\n' "$*" >&2; }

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
        fail2ban_error "Unable to write module result file."
        return 1
    }
    return 0
}

require_root() {
    if (( EUID != 0 )); then
        fail2ban_error "Root privileges are required. Run RabbitBoot with sudo."
        return 1
    fi
}

load_core() {
    local root=${RABBITBOOT_ROOT:-}
    if [[ -z $root ]]; then
        local parent=${MODULE_DIR%/*}
        parent=${parent%/*}
        root=$(cd -- "$parent" >/dev/null 2>&1 && pwd -P) || {
            fail2ban_error "Unable to resolve the RabbitBoot project root."
            return 1
        }
    fi
    local core_file fn
    for core_file in "${root}/core/system_info.sh" "${root}/core/package_manager.sh"; do
        if [[ ! -r $core_file ]]; then
            fail2ban_error "Core library not found: ${core_file}"
            return 1
        fi
        # shellcheck source=/dev/null
        source "$core_file" || {
            fail2ban_error "Failed to load core library: ${core_file}"
            return 1
        }
    done
    for fn in system_info_collect package_manager_supported \
        package_manager_supported_names package_manager_query_command \
        package_manager_install_command package_manager_package_available \
        package_manager_query_state package_manager_install; do
        if ! declare -F "$fn" >/dev/null 2>&1; then
            fail2ban_error "Core libraries do not provide ${fn}()."
            return 1
        fi
    done
}

require_command() {
    command -v "$1" >/dev/null 2>&1 || {
        fail2ban_error "Required command not found: $1"
        return 1
    }
}

resolve_package_spec() {
    PACKAGE=""
    PM_CMD=""
    QUERY_CMD=""
    if ! package_manager_supported "$PM"; then
        if [[ -z $PM || $PM == Unknown ]]; then
            fail2ban_error "Unable to detect a supported package manager (detected: '${PM:-empty}')."
        else
            fail2ban_error "Unsupported package manager: '${PM}'."
        fi
        fail2ban_error "Supported package managers: $(package_manager_supported_names)."
        return 1
    fi
    PACKAGE="fail2ban"
    PM_CMD=$(package_manager_install_command "$PM") || {
        fail2ban_error "No installation command available for package manager '${PM}'."
        return 1
    }
    QUERY_CMD=$(package_manager_query_command "$PM") || {
        fail2ban_error "No package-state query available for package manager '${PM}'."
        return 1
    }
}

verify_package() {
    if ! require_command fail2ban-client; then
        fail2ban_error "Required executable not found: fail2ban-client"
        return 1
    fi
    return 0
}
main() {
    if ! require_root; then
        report_result failed "" "Root privileges are required."
        return 1
    fi
    if ! load_core; then
        report_result failed "" "Core libraries could not be loaded."
        return 1
    fi
    if ! system_info_collect; then
        fail2ban_error "System information collection failed."
        report_result failed "" "System information collection failed."
        return 1
    fi
    PM=${SYS_PACKAGE_MANAGER:-Unknown}
    if ! resolve_package_spec; then
        report_result failed "" "Unsupported or undetected package manager."
        return 1
    fi
    fail2ban_info "Detected package manager: ${PM} (package: ${PACKAGE})."
    if ! require_command "$QUERY_CMD" || ! require_command "$PM_CMD"; then
        report_result failed "" "Required package manager command is unavailable."
        return 1
    fi

    if ! package_manager_query_state "$PM" "$PACKAGE"; then
        fail2ban_error "Unable to verify package state for ${PACKAGE}."
        report_result failed "" "Package state could not be verified."
        return 1
    fi
    if [[ $PACKAGE_MANAGER_PACKAGE_STATE == installed ]]; then
        if ! verify_package; then
            report_result failed "" "Installed package verification failed."
            return 1
        fi
        fail2ban_info "${PACKAGE} is already installed. No installation performed."
        if ! report_result already_installed "No installation required."; then
            return 1
        fi
        return 0
    fi

    local avail_rc=0
    package_manager_package_available "$PM" "$PACKAGE" || avail_rc=$?
    case $avail_rc in
        0) ;;
        1)
            fail2ban_warn "Package metadata reports ${PACKAGE} unavailable (${PM}); metadata may be stale, so attempting installation because the package manager may resolve it during the installation transaction."
            ;;
        *)
            fail2ban_warn "Unable to verify package availability for ${PACKAGE} (${PM}); attempting installation and verifying the result."
            ;;
    esac

    fail2ban_info "${PACKAGE} is not installed. Installing with ${PM}..."
    local rc=0
    package_manager_install "$PM" "$PACKAGE" || rc=$?
    if (( rc != 0 )); then
        if (( avail_rc == 1 )); then
            fail2ban_error "Package installation failed for ${PACKAGE} (${PM} exit code ${rc}); package metadata reported it unavailable."
            report_result failed "" "Required package unavailable or package installation failed."
        else
            fail2ban_error "Package installation failed for ${PACKAGE} (${PM} exit code ${rc})."
            report_result failed "" "Package installation failed."
        fi
        return 1
    fi

    fail2ban_info "Package installation command completed; verifying package and executable..."
    if ! package_manager_query_state "$PM" "$PACKAGE"; then
        fail2ban_error "Installation verification failed: unable to verify package state for ${PACKAGE}."
        report_result failed "" "Package installation could not be verified."
        return 1
    fi
    if [[ $PACKAGE_MANAGER_PACKAGE_STATE != installed ]]; then
        fail2ban_error "Installation verification failed: ${PACKAGE} is not installed."
        report_result failed "" "Package installation could not be verified."
        return 1
    fi
    if ! verify_package; then
        report_result failed "" "Installed executable could not be verified."
        return 1
    fi
    fail2ban_info "${PACKAGE} was installed successfully and verified."
    if ! report_result installed "Package installation completed."; then
        return 1
    fi
    return 0
}

if [[ $MODULE_SOURCE == "$0" ]]; then
    main "$@"
    exit $?
fi
