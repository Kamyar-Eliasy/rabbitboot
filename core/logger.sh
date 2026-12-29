#!/usr/bin/env bash
# shellcheck disable=SC2034
# logger.sh - Secure, append-only session logging for RabbitBoot.
#
# Security model (per specification):
#   - logs/ directory must be root-owned with mode 755.
#   - log files must be root-owned with mode 644.
#   - Root may write/modify/delete logs; all users may read.
#   - If running as a non-root user these guarantees cannot be met; RabbitBoot
#     never claims they are met, never weakens existing permissions, and emits
#     a clear warning instead of silently accepting insecure permissions.
#   - Log files are created with O_NOFOLLOW semantics via noclobber + symlink
#     checks, permissions are tightened (never loosened), and every write
#     re-validates that the file is still a regular file we own.
#   - Sensitive values are never passed to the logger by RabbitBoot.

[[ -n ${_RABBITBOOT_LOGGER_LOADED:-} ]] && return 0
_RABBITBOOT_LOGGER_LOADED=1

LOG_DIR=""
LOG_FILE=""
LOG_FILE_READY=0
LOG_SECURITY_OK=0
LOG_SECURITY_WARNING=""

_log_timestamp() {
    date '+%Y-%m-%d %H:%M:%S' 2>/dev/null || printf 'unknown-time'
}

# Validate the security properties of the log directory and current log file.
# Returns 0 only when root ownership + strict permissions are guaranteed.
logger_validate_security() {
    LOG_SECURITY_OK=0
    LOG_SECURITY_WARNING=""

    if [[ -z $LOG_DIR || ! -d $LOG_DIR ]]; then
        LOG_SECURITY_WARNING="Log directory is missing."
        return 1
    fi
    if [[ -L $LOG_DIR ]]; then
        LOG_SECURITY_WARNING="Log directory is a symbolic link; refusing to trust it."
        return 1
    fi

    local dir_uid dir_mode
    dir_uid=$(stat -c '%u' -- "$LOG_DIR" 2>/dev/null) || {
        LOG_SECURITY_WARNING="Cannot read log directory ownership."
        return 1
    }
    dir_mode=$(stat -c '%a' -- "$LOG_DIR" 2>/dev/null) || {
        LOG_SECURITY_WARNING="Cannot read log directory permissions."
        return 1
    }

    local euid
    euid=$(id -u 2>/dev/null || printf '%s' 1000)

    if [[ $euid -eq 0 ]]; then
        # Root: enforce ownership and tighten permissions if needed.
        if [[ $dir_uid -ne 0 ]]; then
            chown 0:0 -- "$LOG_DIR" 2>/dev/null || true
            dir_uid=$(stat -c '%u' -- "$LOG_DIR" 2>/dev/null || printf '%s' 1)
        fi
        # Tighten to 755 or stricter; never loosen (e.g. 700 is acceptable).
        if [[ $dir_mode != "755" && $dir_mode != "750" && $dir_mode != "700" && $dir_mode != "555" && $dir_mode != "500" ]]; then
            chmod 755 -- "$LOG_DIR" 2>/dev/null || true
        fi
        if [[ $dir_uid -eq 0 ]]; then
            LOG_SECURITY_OK=1
            return 0
        fi
        LOG_SECURITY_WARNING="Log directory is not owned by root."
        return 1
    fi

    # Non-root: ownership requirement cannot be guaranteed.
    if [[ $dir_uid -eq 0 ]]; then
        LOG_SECURITY_WARNING="Running as a non-root user: log directory is root-owned but RabbitBoot cannot guarantee root-only write protection for new log files."
    else
        LOG_SECURITY_WARNING="Running as a non-root user ($(id -un 2>/dev/null || printf '%s' "$euid")): logs/ is not root-owned; root-only write protection is NOT guaranteed. New log files are owned by this user."
    fi
    return 1
}

# Create a brand new log file for this session. Never overwrites an existing file.
logger_init() {
    local root=${1:-${RABBITBOOT_ROOT:-}}
    LOG_DIR="${root}/logs"
    LOG_FILE=""
    LOG_FILE_READY=0

    if [[ -z $root ]]; then
        LOG_SECURITY_WARNING="Project root is unknown; file logging disabled."
        return 1
    fi

    if [[ -L $LOG_DIR ]]; then
        LOG_SECURITY_WARNING="Log directory is a symbolic link; file logging disabled."
        return 1
    fi
    if [[ ! -d $LOG_DIR ]]; then
        if ! mkdir -m 755 -- "$LOG_DIR" 2>/dev/null; then
            LOG_SECURITY_WARNING="Cannot create log directory; file logging disabled."
            return 1
        fi
    fi

    local base ts candidate n=0
    ts=$(date '+%Y-%m-%d_%H-%M-%S' 2>/dev/null || printf 'unknown')
    base="RabbitBoot_${ts}"

    while :; do
        if (( n == 0 )); then
            candidate="${LOG_DIR}/${base}.log"
        else
            candidate="${LOG_DIR}/${base}_${n}.log"
        fi
        # Atomic, non-clobbering creation with a safe umask (=> 0644).
        if ( umask 022; set -o noclobber; : > "$candidate" ) 2>/dev/null; then
            LOG_FILE=$candidate
            break
        fi
        if [[ -L $candidate ]]; then
            LOG_SECURITY_WARNING="Refusing to use symlinked log path."
            return 1
        fi
        if [[ -f $candidate ]]; then
            n=$((n + 1))
            continue
        fi
        LOG_SECURITY_WARNING="Cannot create log file in ${LOG_DIR}."
        return 1
    done

    LOG_FILE_READY=1

    local euid
    euid=$(id -u 2>/dev/null || printf '%s' 1000)
    if [[ $euid -eq 0 ]]; then
        chown 0:0 -- "$LOG_FILE" 2>/dev/null || true
        chmod 644 -- "$LOG_FILE" 2>/dev/null || true
    else
        # Tighten only; never expose logs to other users beyond owner-read/write.
        chmod 600 -- "$LOG_FILE" 2>/dev/null || true
    fi

    logger_validate_security || true

    # Validate the file itself.
    if [[ -L $LOG_FILE || ! -f $LOG_FILE ]]; then
        LOG_SECURITY_WARNING="Log file failed validation; file logging disabled."
        LOG_FILE_READY=0
        LOG_FILE=""
        return 1
    fi
    local file_uid
    file_uid=$(stat -c '%u' -- "$LOG_FILE" 2>/dev/null || printf '%s' -1)
    if [[ $euid -eq 0 && $file_uid -ne 0 ]]; then
        LOG_SECURITY_WARNING="Log file is not owned by root."
        LOG_SECURITY_OK=0
    fi
    return 0
}

# Append a single log line. Returns 0 on success, 1 on failure. Never crashes.
logger_write() {
    local level=$1 message=$2
    local ts line

    case $level in
        INFO|SUCCESS|WARNING|ERROR|DEBUG) ;;
        *) level=INFO ;;
    esac

    ts=$(_log_timestamp)
    line="[${ts}] [${level}] ${message}"

    # Always keep stdout clean: log only to the file.
    if [[ $LOG_FILE_READY -ne 1 || -z $LOG_FILE ]]; then
        return 1
    fi
    # Re-validate on every write to block symlink/replacement attacks.
    if [[ -L $LOG_FILE || ! -f $LOG_FILE ]]; then
        LOG_FILE_READY=0
        return 1
    fi
    local file_uid euid
    file_uid=$(stat -c '%u' -- "$LOG_FILE" 2>/dev/null || printf '%s' -1)
    euid=$(id -u 2>/dev/null || printf '%s' 1000)
    if [[ $euid -eq 0 && $file_uid -ne 0 ]]; then
        LOG_FILE_READY=0
        return 1
    fi
    if [[ $euid -ne 0 && $file_uid -ne $euid ]]; then
        LOG_FILE_READY=0
        return 1
    fi

    { printf '%s\n' "$line" >> "$LOG_FILE"; } 2>/dev/null || return 1
    return 0
}

log_info()    { logger_write INFO "$1" || true; }
log_success() { logger_write SUCCESS "$1" || true; }
log_warning() { logger_write WARNING "$1" || true; }
log_error()   { logger_write ERROR "$1" || true; }
log_debug()   { logger_write DEBUG "$1" || true; }
