#!/usr/bin/env bash
# package_manager.sh - Shared package manager helpers for RabbitBoot modules.
# Package-manager-specific command selection, state queries and installation
# commands live here so modules do not duplicate package manager logic.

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

# Install a package using the detected package manager.
package_manager_install() {
    local pm=${1:-} package=${2:-}
    case $pm in
        APT)
            DEBIAN_FRONTEND=noninteractive apt-get install -y "$package"
            ;;
        DNF)
            dnf install -y "$package"
            ;;
        YUM)
            yum install -y "$package"
            ;;
        Pacman)
            pacman --noconfirm -S "$package"
            ;;
        Zypper)
            zypper --non-interactive install "$package"
            ;;
        *)
            return 1
            ;;
    esac
}
