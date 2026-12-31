#!/usr/bin/env bash
# M_S_network_tools - Install command-line network troubleshooting utilities.
# Installation only: installs curl, wget, dig, traceroute, mtr and tcpdump. Does not modify network, DNS, routing, firewall, or service configuration.

set -u
set -o pipefail

MODULE_SOURCE=${BASH_SOURCE[0]}
case $MODULE_SOURCE in
    */*) MODULE_DIR=${MODULE_SOURCE%/*} ;;
    *) MODULE_DIR=. ;;
esac
MODULE_DIR=$(cd -- "$MODULE_DIR" >/dev/null 2>&1 && pwd -P) || MODULE_DIR=""

PM=""
PM_CMD=""
QUERY_CMD=""
COMPONENTS=("curl" "wget" "dig" "traceroute" "mtr" "tcpdump")
COMP_EXPECTED=("curl" "wget" "dig" "traceroute" "mtr" "tcpdump")
PACKAGE_CANDIDATES=()
SELECTED_PACKAGES=()
MISSING_COMPONENTS=()
MISSING_PACKAGES=()
INSTALLED_COMPONENTS=()
UNAVAILABLE_PACKAGES=()
UNVERIFIED_PACKAGES=()

net_info() { printf 'M_S_network_tools: %s\n' "$*"; }
net_warn() { printf 'M_S_network_tools: WARNING: %s\n' "$*" >&2; }
net_error() { printf 'M_S_network_tools: ERROR: %s\n' "$*" >&2; }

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
        net_error "Unable to write module result file."
        return 1
    }
    return 0
}

require_root() {
    if (( EUID != 0 )); then
        net_error "Root privileges are required. Run RabbitBoot with sudo."
        return 1
    fi
}

load_core() {
    local root=${RABBITBOOT_ROOT:-}
    if [[ -z $root ]]; then
        local parent=${MODULE_DIR%/*}
        parent=${parent%/*}
        root=$(cd -- "$parent" >/dev/null 2>&1 && pwd -P) || {
            net_error "Unable to resolve the RabbitBoot project root."
            return 1
        }
    fi
    local core_file fn
    for core_file in "${root}/core/system_info.sh" "${root}/core/package_manager.sh"; do
        if [[ ! -r $core_file ]]; then
            net_error "Core library not found: ${core_file}"
            return 1
        fi
        # shellcheck source=/dev/null
        source "$core_file" || {
            net_error "Failed to load core library: ${core_file}"
            return 1
        }
    done
    for fn in system_info_collect package_manager_supported \
        package_manager_supported_names package_manager_query_command \
        package_manager_install_command package_manager_package_available \
        package_manager_query_state package_manager_install; do
        if ! declare -F "$fn" >/dev/null 2>&1; then
            net_error "Core libraries do not provide ${fn}()."
            return 1
        fi
    done
}

require_command() {
    command -v "$1" >/dev/null 2>&1 || {
        net_error "Required command not found: $1"
        return 1
    }
}

resolve_package_candidates() {
    PM_CMD=""
    QUERY_CMD=""
    PACKAGE_CANDIDATES=()
    if ! package_manager_supported "$PM"; then
        if [[ -z $PM || $PM == Unknown ]]; then
            net_error "Unable to detect a supported package manager (detected: '${PM:-empty}')."
        else
            net_error "Unsupported package manager: '${PM}'."
        fi
        net_error "Supported package managers: $(package_manager_supported_names)."
        return 1
    fi
    PM_CMD=$(package_manager_install_command "$PM") || {
        net_error "No installation command available for package manager '${PM}'."
        return 1
    }
    QUERY_CMD=$(package_manager_query_command "$PM") || {
        net_error "No package-state query available for package manager '${PM}'."
        return 1
    }
    case $PM in
        APT)
            PACKAGE_CANDIDATES=("curl" "wget" "dnsutils bind9-dnsutils" "traceroute" "mtr-tiny mtr" "tcpdump")
            ;;
        DNF|YUM)
            PACKAGE_CANDIDATES=("curl" "wget" "bind-utils" "traceroute" "mtr" "tcpdump")
            ;;
        Pacman)
            PACKAGE_CANDIDATES=("curl" "wget" "bind bind-tools" "traceroute" "mtr" "tcpdump")
            ;;
        Zypper)
            PACKAGE_CANDIDATES=("curl" "wget" "bind-utils bind-tools" "traceroute" "mtr" "tcpdump")
            ;;
    esac
    if (( ${#PACKAGE_CANDIDATES[@]} != ${#COMPONENTS[@]} )); then
        net_error "Internal package mapping error for ${PM}."
        return 1
    fi
}

verify_component() {
    local idx=$1 cmd found=0
    for cmd in ${COMP_EXPECTED[idx]}; do
        if command -v "$cmd" >/dev/null 2>&1; then
            found=1
            break
        fi
    done
    if (( ! found )); then
        net_error "Required executable not found for ${COMPONENTS[idx]}: ${COMP_EXPECTED[idx]}"
        return 1
    fi
    return 0
}
verify_all_components() {
    local i
    for (( i = 0; i < ${#COMPONENTS[@]}; i++ )); do
        verify_component "$i" || return 1
    done
}

add_missing_package() {
    local selected=$1 existing=""
    local p
    for p in "${MISSING_PACKAGES[@]}"; do
        if [[ $p == "$selected" ]]; then
            existing=1
            break
        fi
    done
    if [[ -z $existing ]]; then
        MISSING_PACKAGES+=("$selected")
    fi
}

list_join() {
    local out="" item
    for item in "$@"; do
        if [[ -n $out ]]; then
            out+=", "
        fi
        out+=$item
    done
    if [[ -z $out ]]; then
        out="none"
    fi
    printf '%s' "$out"
}

report_install_failure() {
    local pkg=$1 rc=$2
    local i item j
    local -a failed=() pending=()
    for (( i = 0; i < ${#COMPONENTS[@]}; i++ )); do
        if [[ ${SELECTED_PACKAGES[i]:-} == "$pkg" ]]; then
            failed+=("${COMPONENTS[i]}")
        fi
    done
    for item in "${MISSING_COMPONENTS[@]}"; do
        local is_failed=0 is_installed=0
        for j in "${failed[@]}"; do
            [[ $j == "$item" ]] && is_failed=1
        done
        for j in "${INSTALLED_COMPONENTS[@]}"; do
            [[ $j == "$item" ]] && is_installed=1
        done
        if (( ! is_failed && ! is_installed )); then
            pending+=("$item")
        fi
    done
    local installed_text failed_text pending_text
    installed_text=$(list_join "${INSTALLED_COMPONENTS[@]}")
    failed_text=$(list_join "${failed[@]}")
    pending_text=$(list_join "${pending[@]}")

    local unavailable_hint=0 p
    for p in "${UNAVAILABLE_PACKAGES[@]}"; do
        if [[ $p == "$pkg" ]]; then
            unavailable_hint=1
        fi
    done

    if (( unavailable_hint )); then
        net_error "Package installation failed for ${pkg} (${PM} exit code ${rc}); package metadata reported it unavailable. Installed components: ${installed_text}; failed: ${failed_text}; not installed: ${pending_text}."
        report_result failed "" "Required package unavailable or package installation failed. Package: ${pkg}; installed components: ${installed_text}; failed components: ${failed_text}; not installed components: ${pending_text}."
    else
        net_error "Package installation failed for ${pkg} (${PM} exit code ${rc}). Installed components: ${installed_text}; failed: ${failed_text}; not installed: ${pending_text}."
        report_result failed "" "Package installation failed. Package: ${pkg}; installed components: ${installed_text}; failed components: ${failed_text}; not installed components: ${pending_text}."
    fi
}

resolve_components() {
    SELECTED_PACKAGES=()
    MISSING_COMPONENTS=()
    MISSING_PACKAGES=()
    INSTALLED_COMPONENTS=()
    UNAVAILABLE_PACKAGES=()
    UNVERIFIED_PACKAGES=()
    local i candidate found selected avail_rc first_unverified
    for (( i = 0; i < ${#COMPONENTS[@]}; i++ )); do
        local -a candidates=()
        read -r -a candidates <<< "${PACKAGE_CANDIDATES[i]}"
        SELECTED_PACKAGES[i]=""
        found=0
        for candidate in "${candidates[@]}"; do
            if ! package_manager_query_state "$PM" "$candidate"; then
                net_error "Unable to verify package state for ${candidate} (${COMPONENTS[i]})."
                return 2
            fi
            if [[ $PACKAGE_MANAGER_PACKAGE_STATE == installed ]]; then
                SELECTED_PACKAGES[i]=$candidate
                found=1
                INSTALLED_COMPONENTS+=("${COMPONENTS[i]}")
                net_info "${COMPONENTS[i]} is already installed (package: ${candidate})."
                break
            fi
        done
        if (( found )); then
            continue
        fi

        selected=""
        local unavailable="" unverifiable="" first_unverified=""
        for candidate in "${candidates[@]}"; do
            avail_rc=0
            package_manager_package_available "$PM" "$candidate" || avail_rc=$?
            if (( avail_rc == 0 )); then
                selected=$candidate
                break
            elif (( avail_rc == 1 )); then
                unavailable+=" ${candidate}"
            else
                unverifiable+=" ${candidate}"
                if [[ -z $first_unverified ]]; then
                    first_unverified=$candidate
                fi
            fi
        done
        if [[ -z $selected ]]; then
            local existing=""
            local p
            if [[ -n $unverifiable ]]; then
                selected=$first_unverified
                for p in "${UNVERIFIED_PACKAGES[@]}"; do
                    if [[ $p == "$selected" ]]; then
                        existing=1
                        break
                    fi
                done
                if [[ -z $existing ]]; then
                    UNVERIFIED_PACKAGES+=("$selected")
                fi
                net_warn "Unable to verify package availability for ${COMPONENTS[i]} (${PM}:${unverifiable}); attempting installation and verifying the result."
            else
                selected=${candidates[0]}
                for p in "${UNAVAILABLE_PACKAGES[@]}"; do
                    if [[ $p == "$selected" ]]; then
                        existing=1
                        break
                    fi
                done
                if [[ -z $existing ]]; then
                    UNAVAILABLE_PACKAGES+=("$selected")
                fi
                net_warn "Package metadata reports ${COMPONENTS[i]} unavailable (${PM}:${unavailable}); metadata may be stale, so attempting installation because the package manager may resolve it during the installation transaction."
            fi
        fi
        SELECTED_PACKAGES[i]=$selected
        MISSING_COMPONENTS+=("${COMPONENTS[i]}")
        add_missing_package "$selected"
    done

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
        net_error "System information collection failed."
        report_result failed "" "System information collection failed."
        return 1
    fi
    PM=${SYS_PACKAGE_MANAGER:-Unknown}
    if ! resolve_package_candidates; then
        report_result failed "" "Unsupported or undetected package manager."
        return 1
    fi
    net_info "Detected package manager: ${PM}."
    if ! require_command "$QUERY_CMD" || ! require_command "$PM_CMD"; then
        report_result failed "" "Required package manager command is unavailable."
        return 1
    fi

    local resolve_rc=0
    resolve_components || resolve_rc=$?
    if (( resolve_rc == 2 )); then
        report_result failed "" "Package state could not be verified."
        return 1
    elif (( resolve_rc != 0 )); then
        report_result failed "" "Component resolution failed."
        return 1
    fi

    if (( ${#MISSING_PACKAGES[@]} == 0 )); then
        if ! verify_all_components; then
            report_result failed "" "Installed verification failed."
            return 1
        fi
        net_info "All required components are already installed. No installation performed."
        if ! report_result already_installed "No installation required."; then
            return 1
        fi
        return 0
    fi

    local pkg rc i
    for pkg in "${MISSING_PACKAGES[@]}"; do
        net_info "Installing package: ${pkg}"
        rc=0
        package_manager_install "$PM" "$pkg" || rc=$?
        if (( rc != 0 )); then
            report_install_failure "$pkg" "$rc"
            return 1
        fi
        for (( i = 0; i < ${#COMPONENTS[@]}; i++ )); do
            if [[ ${SELECTED_PACKAGES[i]} == "$pkg" ]]; then
                INSTALLED_COMPONENTS+=("${COMPONENTS[i]}")
            fi
        done
    done

    net_info "Package installation commands completed; verifying all components..."
    local i selected
    for (( i = 0; i < ${#COMPONENTS[@]}; i++ )); do
        selected=${SELECTED_PACKAGES[i]}
        if ! package_manager_query_state "$PM" "$selected"; then
            net_error "Installation verification failed: unable to verify package state for ${selected} (${COMPONENTS[i]})."
            report_result failed "" "Package installation could not be verified."
            return 1
        fi
        if [[ $PACKAGE_MANAGER_PACKAGE_STATE != installed ]]; then
            net_error "Installation verification failed: ${selected} is not installed (${COMPONENTS[i]})."
            report_result failed "" "Package installation could not be verified."
            return 1
        fi
    done
    if ! verify_all_components; then
        report_result failed "" "Installed verification failed."
        return 1
    fi
    net_info "All required components were installed successfully and verified."
    if ! report_result installed "Package installation completed."; then
        return 1
    fi
    return 0
}

if [[ $MODULE_SOURCE == "$0" ]]; then
    main "$@"
    exit $?
fi
