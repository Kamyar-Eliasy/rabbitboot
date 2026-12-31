#!/usr/bin/env bash
# package_manager.sh - Shared package manager helpers for RabbitBoot modules.
# shellcheck disable=SC2034 # Shared state is read by modules after helper calls.
# Package-manager-specific command selection, state queries and installation
# commands live here so modules do not duplicate package manager logic.

[[ -n ${_RABBITBOOT_PACKAGE_MANAGER_LOADED:-} ]] && return 0
_RABBITBOOT_PACKAGE_MANAGER_LOADED=1

PACKAGE_MANAGER_PACKAGE_STATE=""
PACKAGE_MANAGER_SERVICE_SUPPRESSION=""
PACKAGE_MANAGER_POLICY_RC_D_CREATED=""
PACKAGE_MANAGER_POLICY_RC_D_INODE=""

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

# Check whether a package is available from the currently configured repositories.
# Returns 0 if available, 1 if unavailable, 2 if availability could not be checked.
package_manager_package_available() {
    local pm=${1:-} package=${2:-} rc=0
    [[ -n $package ]] || return 2

    case $pm in
        APT)
            command -v apt-cache >/dev/null 2>&1 || return 2
            apt-cache show "$package" >/dev/null 2>&1 || rc=$?
            ;;
        DNF)
            command -v dnf >/dev/null 2>&1 || return 2
            dnf --cacheonly info "$package" >/dev/null 2>&1 || rc=$?
            ;;
        YUM)
            command -v yum >/dev/null 2>&1 || return 2
            yum -C info "$package" >/dev/null 2>&1 || rc=$?
            ;;
        Pacman)
            command -v pacman >/dev/null 2>&1 || return 2
            pacman -Si "$package" >/dev/null 2>&1 || rc=$?
            ;;
        Zypper)
            command -v zypper >/dev/null 2>&1 || return 2
            zypper --non-interactive --no-refresh info "$package" >/dev/null 2>&1 || rc=$?
            ;;
        *)
            return 2
            ;;
    esac

    if (( rc == 0 )); then
        return 0
    fi
    if (( rc == 1 || rc == 100 || rc == 104 )); then
        return 1
    fi
    return 2
}

# Create a temporary policy-rc.d that prevents maintainer scripts from starting
# services. Never overwrites an existing administrator-defined policy.
# Returns 0 if created, 2 if the policy already exists, 1 on error.
_pm_create_policy_rc_d() {
    local target=$1 dir tmp
    dir=${target%/*}
    [[ -n $dir ]] || dir=/
    [[ -d $dir && ! -L $dir ]] || return 1

    tmp=$(umask 022; mktemp "${dir}/.rabbitboot-policy-rc.XXXXXX") || return 1
    if ! {
        printf '#!/bin/sh\n'
        printf '# Temporary RabbitBoot service-start suppression policy.\n'
        printf 'exit 101\n'
    } > "$tmp"; then
        rm -f -- "$tmp"
        return 1
    fi
    if ! chmod 755 -- "$tmp"; then
        rm -f -- "$tmp"
        return 1
    fi

    if ! ln -- "$tmp" "$target" 2>/dev/null; then
        rm -f -- "$tmp"
        if [[ -e $target || -L $target ]]; then
            return 2
        fi
        return 1
    fi
    rm -f -- "$tmp"
    return 0
}

_pm_cleanup_created_policy() {
    local path=${PACKAGE_MANAGER_POLICY_RC_D_CREATED:-}
    if [[ -n $path ]]; then
        local current_inode=""
        current_inode=$(stat -c '%d:%i' -- "$path" 2>/dev/null || true)
        if [[ -n $current_inode && $current_inode == "${PACKAGE_MANAGER_POLICY_RC_D_INODE:-}" && -f $path && ! -L $path ]]; then
            rm -f -- "$path"
        fi
        PACKAGE_MANAGER_POLICY_RC_D_CREATED=""
        PACKAGE_MANAGER_POLICY_RC_D_INODE=""
    fi
}

_pm_restore_trap() {
    local signal=$1 spec=$2
    if [[ -n $spec ]]; then
        eval "$spec"
    else
        trap - "$signal"
    fi
}

# Install a package using the detected package manager.
# Before installing, establish a narrowly scoped temporary service-start
# suppression. On APT this is a temporary policy-rc.d that exits 101. An
# existing policy-rc.d is never modified: installation is blocked instead.
# Other package managers have no safe temporary suppression mechanism here, so
# installation is blocked as well rather than risking service auto-start.
# The temporary policy and trap state are always restored before returning or
# exiting. Returns 3 when installation was blocked for service suppression.
package_manager_install() {
    local pm=${1:-} package=${2:-}
    [[ -n $package ]] || return 1
    PACKAGE_MANAGER_SERVICE_SUPPRESSION=""
    PACKAGE_MANAGER_POLICY_RC_D_CREATED=""
    PACKAGE_MANAGER_POLICY_RC_D_INODE=""

    local policy_path=${RABBITBOOT_POLICY_RC_D:-/usr/sbin/policy-rc.d}
    case $pm in
        APT)
            if [[ -e $policy_path || -L $policy_path ]]; then
                PACKAGE_MANAGER_SERVICE_SUPPRESSION="existing-policy-rc.d"
                return 3
            fi
            if [[ -z ${RABBITBOOT_POLICY_RC_D:-} && $EUID -ne 0 ]]; then
                PACKAGE_MANAGER_SERVICE_SUPPRESSION="unavailable"
                return 3
            fi
            local create_rc=0
            _pm_create_policy_rc_d "$policy_path" || create_rc=$?
            if (( create_rc == 0 )); then
                PACKAGE_MANAGER_SERVICE_SUPPRESSION="temporary-policy-rc.d"
            elif (( create_rc == 2 )); then
                PACKAGE_MANAGER_SERVICE_SUPPRESSION="existing-policy-rc.d"
                return 3
            else
                PACKAGE_MANAGER_SERVICE_SUPPRESSION="unavailable"
                return 3
            fi
            ;;
        DNF|YUM|Pacman|Zypper)
            PACKAGE_MANAGER_SERVICE_SUPPRESSION="unsupported"
            return 3
            ;;
        *)
            return 1
            ;;
    esac

    local old_int="" old_term="" old_hup="" old_exit=""
    PACKAGE_MANAGER_POLICY_RC_D_CREATED=$policy_path
    PACKAGE_MANAGER_POLICY_RC_D_INODE=$(stat -c '%d:%i' -- "$policy_path" 2>/dev/null || true)
    if [[ -z $PACKAGE_MANAGER_POLICY_RC_D_INODE ]]; then
        _pm_cleanup_created_policy
        PACKAGE_MANAGER_SERVICE_SUPPRESSION="unavailable"
        return 3
    fi
    old_int=$(trap -p INT)
    old_term=$(trap -p TERM)
    old_hup=$(trap -p HUP)
    old_exit=$(trap -p EXIT)
    trap '_pm_cleanup_created_policy' EXIT
    trap '_pm_cleanup_created_policy; _pm_restore_trap INT "$old_int"; _pm_restore_trap TERM "$old_term"; _pm_restore_trap HUP "$old_hup"; _pm_restore_trap EXIT "$old_exit"; exit 130' INT
    trap '_pm_cleanup_created_policy; _pm_restore_trap INT "$old_int"; _pm_restore_trap TERM "$old_term"; _pm_restore_trap HUP "$old_hup"; _pm_restore_trap EXIT "$old_exit"; exit 143' TERM
    trap '_pm_cleanup_created_policy; _pm_restore_trap INT "$old_int"; _pm_restore_trap TERM "$old_term"; _pm_restore_trap HUP "$old_hup"; _pm_restore_trap EXIT "$old_exit"; exit 129' HUP

    local rc=0
    case $pm in
        APT)
            DEBIAN_FRONTEND=noninteractive apt-get install -y "$package" || rc=$?
            ;;
    esac

    _pm_cleanup_created_policy
    _pm_restore_trap INT "$old_int"
    _pm_restore_trap TERM "$old_term"
    _pm_restore_trap HUP "$old_hup"
    _pm_restore_trap EXIT "$old_exit"
    return "$rc"
}
