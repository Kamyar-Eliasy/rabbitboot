#!/usr/bin/env bash
# package_manager.sh - Shared package manager helpers for RabbitBoot modules.
# shellcheck disable=SC2034 # Shared state is read by modules after helper calls.
# Package-manager-specific command selection, state queries, availability checks
# and installation commands live here so modules do not duplicate package manager logic.

[[ -n ${_RABBITBOOT_PACKAGE_MANAGER_LOADED:-} ]] && return 0
_RABBITBOOT_PACKAGE_MANAGER_LOADED=1

PACKAGE_MANAGER_PACKAGE_STATE=""

package_manager_supported() {
    case ${1:-} in
        APT|DNF|YUM|Pacman|Zypper) return 0 ;;
        *) return 1 ;;
    esac
}

package_manager_supported_names() {
    printf 'APT, DNF, YUM, Pacman, Zypper'
}

package_manager_query_command() {
    case ${1:-} in
        APT) printf 'dpkg-query' ;;
        DNF|YUM|Zypper) printf 'rpm' ;;
        Pacman) printf 'pacman' ;;
        *) return 1 ;;
    esac
}

package_manager_install_command() {
    case ${1:-} in
        APT) printf 'apt-get' ;;
        DNF) printf 'dnf' ;;
        YUM) printf 'yum' ;;
        Pacman) printf 'pacman' ;;
        Zypper) printf 'zypper' ;;
        *) return 1 ;;
    esac
}

# Query the installed state using package-manager metadata, never the binary.
# Sets PACKAGE_MANAGER_PACKAGE_STATE to installed or not-installed.
# Returns 0 when the state was determined, 1 when it cannot be verified.
package_manager_query_state() {
    local pm=${1:-} package=${2:-} rc=0
    PACKAGE_MANAGER_PACKAGE_STATE=""

    case $pm in
        APT)
            local status=""
            # shellcheck disable=SC2016 # ${Status} is a dpkg-query format placeholder.
            status=$(dpkg-query -W -f='${Status}' "$package" 2>/dev/null) || rc=$?
            if (( rc == 0 )); then
                case $status in
                    "install ok installed")
                        PACKAGE_MANAGER_PACKAGE_STATE="installed"
                        ;;
                    *"not-installed"*|*"config-files"*)
                        PACKAGE_MANAGER_PACKAGE_STATE="not-installed"
                        ;;
                    *)
                        return 1
                        ;;
                esac
            elif (( rc == 1 )); then
                PACKAGE_MANAGER_PACKAGE_STATE="not-installed"
            else
                return 1
            fi
            ;;
        DNF|YUM|Zypper)
            rpm -q "$package" >/dev/null 2>&1 || rc=$?
            if (( rc == 0 )); then
                PACKAGE_MANAGER_PACKAGE_STATE="installed"
            elif (( rc == 1 )); then
                PACKAGE_MANAGER_PACKAGE_STATE="not-installed"
            else
                return 1
            fi
            ;;
        Pacman)
            pacman -Q "$package" >/dev/null 2>&1 || rc=$?
            if (( rc == 0 )); then
                PACKAGE_MANAGER_PACKAGE_STATE="installed"
            elif (( rc == 1 )); then
                PACKAGE_MANAGER_PACKAGE_STATE="not-installed"
            else
                return 1
            fi
            ;;
        *)
            return 1
            ;;
    esac

    [[ -n $PACKAGE_MANAGER_PACKAGE_STATE ]]
}

# Return 0 when captured package-manager output indicates that a package is
# simply absent from the configured repositories (as opposed to a query error).
_pm_availability_output_indicates_missing() {
    local pm=${1:-} output=${2:-}
    [[ -n $output ]] || return 1
    case $pm in
        APT)
            printf '%s' "$output" | grep -Eiq 'no packages found|unable to locate package'
            ;;
        DNF)
            printf '%s' "$output" | grep -Eiq 'no matching packages|no match for argument|no package .* available|nothing to do'
            ;;
        YUM)
            printf '%s' "$output" | grep -Eiq 'no matching packages|no match for argument|no package .* available|nothing to do'
            ;;
        Pacman)
            printf '%s' "$output" | grep -Eiq "package .* was not found|target not found|package .* not found"
            ;;
        *)
            return 1
            ;;
    esac
}

# Check whether a package is available from the currently configured repositories.
# Uses each package manager's normal metadata query so configured repositories are
# respected; RabbitBoot never adds repositories or imports keys. The query uses live
# package-manager metadata behavior (not forced offline/cache-only modes), and a
# query failure is distinguished from a confident "package unavailable" result.
#
# Returns 0 if available, 1 if unavailable according to package metadata,
# and 2 if availability could not be verified (query failure, missing command,
# stale/unusable metadata, repository or lock problem). Modules treat 1 and 2 as
# advisory and still attempt installation because the package manager may resolve
# the package during the real transaction.
package_manager_package_available() {
    local pm=${1:-} package=${2:-} rc=0 output=""
    [[ -n $package ]] || return 2

    case $pm in
        APT)
            command -v apt-cache >/dev/null 2>&1 || return 2
            output=$(apt-cache show "$package" 2>&1) || rc=$?
            if (( rc == 0 )); then
                return 0
            fi
            if (( rc == 100 )) && { [[ -z $output ]] || _pm_availability_output_indicates_missing APT "$output"; }; then
                return 1
            fi
            return 2
            ;;
        DNF)
            command -v dnf >/dev/null 2>&1 || return 2
            output=$(dnf info "$package" 2>&1) || rc=$?
            if (( rc == 0 )); then
                return 0
            fi
            if (( rc == 1 )) && _pm_availability_output_indicates_missing DNF "$output"; then
                return 1
            fi
            return 2
            ;;
        YUM)
            command -v yum >/dev/null 2>&1 || return 2
            output=$(yum info "$package" 2>&1) || rc=$?
            if (( rc == 0 )); then
                return 0
            fi
            if (( rc == 1 )) && _pm_availability_output_indicates_missing YUM "$output"; then
                return 1
            fi
            return 2
            ;;
        Pacman)
            command -v pacman >/dev/null 2>&1 || return 2
            output=$(pacman -Si "$package" 2>&1) || rc=$?
            if (( rc == 0 )); then
                return 0
            fi
            if (( rc == 1 )) && _pm_availability_output_indicates_missing Pacman "$output"; then
                return 1
            fi
            return 2
            ;;
        Zypper)
            command -v zypper >/dev/null 2>&1 || return 2
            output=$(zypper --non-interactive info "$package" 2>&1) || rc=$?
            if (( rc == 0 )); then
                return 0
            fi
            if (( rc == 104 )); then
                return 1
            fi
            return 2
            ;;
        *)
            return 2
            ;;
    esac
}

# Install a package using the detected package manager.
# Normal package-manager and package-maintainer behavior is allowed, including
# service startup or enablement performed by distribution packages.
# Returns 0 on success, 1 for invalid input/unknown package manager, 127 when the
# package manager executable is unavailable, or the package manager's exit code.
package_manager_install() {
    local pm=${1:-} package=${2:-} cmd="" rc=0
    [[ -n $package ]] || return 1

    cmd=$(package_manager_install_command "$pm") || return 1
    if ! command -v "$cmd" >/dev/null 2>&1; then
        printf 'package_manager_install: package manager command not found: %s\n' "$cmd" >&2
        return 127
    fi

    case $pm in
        APT)
            DEBIAN_FRONTEND=noninteractive apt-get install -y "$package" || rc=$?
            ;;
        DNF)
            dnf install -y "$package" || rc=$?
            ;;
        YUM)
            yum install -y "$package" || rc=$?
            ;;
        Pacman)
            pacman --noconfirm -S "$package" || rc=$?
            ;;
        Zypper)
            zypper --non-interactive install "$package" || rc=$?
            ;;
        *)
            return 1
            ;;
    esac

    return "$rc"
}
