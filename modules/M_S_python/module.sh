#!/usr/bin/env bash
# M_S_python - Install Python 3, pip and virtual environment support.
# Installation only: installs Python 3, pip and venv support without changing defaults or installing Python packages.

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
PYTHON_BIN=""
COMPONENTS=("Python 3" "pip" "venv support")
PACKAGE_CANDIDATES=()
SELECTED_PACKAGES=()
MISSING_COMPONENTS=()
MISSING_PACKAGES=()

python_info() { printf 'M_S_monitoring_tools: %s\n' "$*"; }
python_error() { printf 'M_S_monitoring_tools: ERROR: %s\n' "$*" >&2; }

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
        python_error "Unable to write module result file."
        return 1
    }
    return 0
}

require_root() {
    if (( EUID != 0 )); then
        python_error "Root privileges are required. Run RabbitBoot with sudo."
        return 1
    fi
}

load_core() {
    local root=${RABBITBOOT_ROOT:-}
    if [[ -z $root ]]; then
        local parent=${MODULE_DIR%/*}
        parent=${parent%/*}
        root=$(cd -- "$parent" >/dev/null 2>&1 && pwd -P) || {
            python_error "Unable to resolve the RabbitBoot project root."
            return 1
        }
    fi
    local core_file fn
    for core_file in "${root}/core/system_info.sh" "${root}/core/package_manager.sh"; do
        if [[ ! -r $core_file ]]; then
            python_error "Core library not found: ${core_file}"
            return 1
        fi
        # shellcheck source=/dev/null
        source "$core_file" || {
            python_error "Failed to load core library: ${core_file}"
            return 1
        }
    done
    for fn in system_info_collect package_manager_supported \
        package_manager_supported_names package_manager_query_command \
        package_manager_install_command package_manager_package_available \
        package_manager_query_state package_manager_install; do
        if ! declare -F "$fn" >/dev/null 2>&1; then
            python_error "Core libraries do not provide ${fn}()."
            return 1
        fi
    done
}

require_command() {
    command -v "$1" >/dev/null 2>&1 || {
        python_error "Required command not found: $1"
        return 1
    }
}

resolve_package_candidates() {
    PM_CMD=""
    QUERY_CMD=""
    PACKAGE_CANDIDATES=()
    if ! package_manager_supported "$PM"; then
        if [[ -z $PM || $PM == Unknown ]]; then
            python_error "Unable to detect a supported package manager (detected: '${PM:-empty}')."
        else
            python_error "Unsupported package manager: '${PM}'."
        fi
        python_error "Supported package managers: $(package_manager_supported_names)."
        return 1
    fi
    PM_CMD=$(package_manager_install_command "$PM") || {
        python_error "No installation command available for package manager '${PM}'."
        return 1
    }
    QUERY_CMD=$(package_manager_query_command "$PM") || {
        python_error "No package-state query available for package manager '${PM}'."
        return 1
    }
    case $PM in
        APT)
            PACKAGE_CANDIDATES=("python3" "python3-pip" "python3-venv")
            PYTHON_BIN="python3"
            ;;
        DNF|YUM)
            PACKAGE_CANDIDATES=("python3" "python3-pip" "python3")
            PYTHON_BIN="python3"
            ;;
        Pacman)
            PACKAGE_CANDIDATES=("python" "python-pip" "python")
            PYTHON_BIN="python"
            ;;
        Zypper)
            PACKAGE_CANDIDATES=("python3" "python3-pip" "python3")
            PYTHON_BIN="python3"
            ;;
    esac
    if (( ${#PACKAGE_CANDIDATES[@]} != ${#COMPONENTS[@]} )); then
        python_error "Internal package mapping error for ${PM}."
        return 1
    fi
}

verify_python_executable() {
    if ! command -v "$PYTHON_BIN" >/dev/null 2>&1; then
        python_error "Required Python interpreter not found: ${PYTHON_BIN}"
        return 1
    fi
    local output=""
    if ! output=$("$PYTHON_BIN" --version 2>&1) || [[ -z $output ]]; then
        python_error "Python interpreter verification failed: ${PYTHON_BIN} --version failed."
        return 1
    fi
    return 0
}

verify_pip_support() {
    if ! command -v "$PYTHON_BIN" >/dev/null 2>&1; then
        python_error "Required Python interpreter not found: ${PYTHON_BIN}"
        return 1
    fi
    local output=""
    if ! output=$("$PYTHON_BIN" -m pip --version 2>&1) || [[ -z $output ]]; then
        python_error "pip verification failed: ${PYTHON_BIN} -m pip --version failed."
        return 1
    fi
    return 0
}

verify_venv_support() {
    if ! command -v "$PYTHON_BIN" >/dev/null 2>&1; then
        python_error "Required Python interpreter not found: ${PYTHON_BIN}"
        return 1
    fi
    local base=${TMPDIR:-${TMP_DIR:-/tmp}}
    local rc=0
    (
        tmp=""
        trap 'if [[ -n $tmp ]]; then rm -rf -- "$tmp"; fi' EXIT
        trap 'exit 130' INT
        trap 'exit 143' TERM
        trap 'exit 129' HUP
        tmp=$(mktemp -d "${base}/rabbitboot-python-venv.XXXXXX") || exit 2
        "$PYTHON_BIN" -m venv "$tmp/venv" || exit 3
        [[ -d "$tmp/venv" ]] || exit 4
    ) || rc=$?
    if (( rc != 0 )); then
        python_error "Python venv verification failed: unable to create a temporary virtual environment (exit code ${rc})."
        return 1
    fi
    return 0
}

verify_component() {
    local idx=$1
    case $idx in
        0) verify_python_executable ;;
        1) verify_pip_support ;;
        2) verify_venv_support ;;
        *)
            python_error "Unknown Python component index: ${idx}"
            return 1
            ;;
    esac
}

verify_all_components() {
    local i
    for (( i = 0; i < ${#COMPONENTS[@]}; i++ )); do
        verify_component "$i" || return 1
    done
}

report_install_blocked() {
    case ${PACKAGE_MANAGER_SERVICE_SUPPRESSION:-} in
        existing-policy-rc.d)
            python_error "Service auto-start suppression unavailable: an existing policy-rc.d was not modified; installation aborted."
            ;;
        unsupported)
            python_error "Service auto-start suppression is not supported safely for ${PM}; installation aborted."
            ;;
        *)
            python_error "Unable to establish temporary service auto-start suppression; installation aborted."
            ;;
    esac
    report_result failed "" "Service auto-start suppression unavailable."
    return 1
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

resolve_components() {
    SELECTED_PACKAGES=()
    MISSING_COMPONENTS=()
    MISSING_PACKAGES=()
    local i candidate found selected avail_rc
    local any_unavailable=0 any_unverifiable=0
    for (( i = 0; i < ${#COMPONENTS[@]}; i++ )); do
        local -a candidates=()
        read -r -a candidates <<< "${PACKAGE_CANDIDATES[i]}"
        SELECTED_PACKAGES[i]=""
        found=0
        for candidate in "${candidates[@]}"; do
            if ! package_manager_query_state "$PM" "$candidate"; then
                python_error "Unable to verify package state for ${candidate} (${COMPONENTS[i]})."
                return 2
            fi
            if [[ $PACKAGE_MANAGER_PACKAGE_STATE == installed ]]; then
                SELECTED_PACKAGES[i]=$candidate
                found=1
                python_info "${COMPONENTS[i]} is already installed (package: ${candidate})."
                break
            fi
        done
        if (( found )); then
            continue
        fi

        selected=""
        local unavailable=""
        local unverifiable=""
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
            fi
        done
        if [[ -z $selected ]]; then
            if [[ -n $unavailable ]]; then
                python_error "Required package unavailable for ${COMPONENTS[i]}:${unavailable}."
                any_unavailable=1
            fi
            if [[ -n $unverifiable ]]; then
                python_error "Unable to verify package availability for ${COMPONENTS[i]}:${unverifiable}."
                any_unverifiable=1
            fi
            continue
        fi
        SELECTED_PACKAGES[i]=$selected
        MISSING_COMPONENTS+=("${COMPONENTS[i]}")
        add_missing_package "$selected"
    done

    if (( any_unverifiable )); then
        return 3
    fi
    if (( any_unavailable )); then
        return 4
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
        python_error "System information collection failed."
        report_result failed "" "System information collection failed."
        return 1
    fi
    PM=${SYS_PACKAGE_MANAGER:-Unknown}
    if ! resolve_package_candidates; then
        report_result failed "" "Unsupported or undetected package manager."
        return 1
    fi
    python_info "Detected package manager: ${PM}."
    if ! require_command "$QUERY_CMD" || ! require_command "$PM_CMD"; then
        report_result failed "" "Required package manager command is unavailable."
        return 1
    fi

    local resolve_rc=0
    resolve_components || resolve_rc=$?
    if (( resolve_rc == 2 )); then
        report_result failed "" "Package state could not be verified."
        return 1
    elif (( resolve_rc == 3 )); then
        report_result failed "" "Package availability could not be verified."
        return 1
    elif (( resolve_rc == 4 )); then
        report_result failed "" "Required package unavailable."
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
        python_info "All required components are already installed. No installation performed."
        if ! report_result already_installed "No installation required."; then
            return 1
        fi
        return 0
    fi

    local pkg rc
    for pkg in "${MISSING_PACKAGES[@]}"; do
        python_info "Installing package: ${pkg}"
        rc=0
        package_manager_install "$PM" "$pkg" || rc=$?
        if (( rc == 3 )); then
            report_install_blocked
            return 1
        fi
        if (( rc != 0 )); then
            python_error "Package installation failed for ${pkg} (${PM} exit code ${rc})."
            report_result failed "" "Package installation failed."
            return 1
        fi
    done

    python_info "Package installation commands completed; verifying all components..."
    local i selected
    for (( i = 0; i < ${#COMPONENTS[@]}; i++ )); do
        selected=${SELECTED_PACKAGES[i]}
        if ! package_manager_query_state "$PM" "$selected"; then
            python_error "Installation verification failed: unable to verify package state for ${selected} (${COMPONENTS[i]})."
            report_result failed "" "Package installation could not be verified."
            return 1
        fi
        if [[ $PACKAGE_MANAGER_PACKAGE_STATE != installed ]]; then
            python_error "Installation verification failed: ${selected} is not installed (${COMPONENTS[i]})."
            report_result failed "" "Package installation could not be verified."
            return 1
        fi
    done
    if ! verify_all_components; then
        report_result failed "" "Installed verification failed."
        return 1
    fi
    python_info "All required components were installed successfully and verified."
    if ! report_result installed "Package installation completed."; then
        return 1
    fi
    return 0
}

if [[ $MODULE_SOURCE == "$0" ]]; then
    main "$@"
    exit $?
fi
