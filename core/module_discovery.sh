#!/usr/bin/env bash
# shellcheck disable=SC2034
# module_discovery.sh - Discover and validate RabbitBoot modules.
# Only metadata is read; module.sh is NEVER executed during discovery.
# Symlinks are never followed.

[[ -n ${_RABBITBOOT_DISCOVERY_LOADED:-} ]] && return 0
_RABBITBOOT_DISCOVERY_LOADED=1

INSTALL_MODULE_DIRS=()
INSTALL_MODULE_NAMES=()
INSTALL_MODULE_DESCS=()
CONFIG_MODULE_DIRS=()
CONFIG_MODULE_NAMES=()
CONFIG_MODULE_DESCS=()
INSTALL_VALID_COUNT=0
INSTALL_INVALID_COUNT=0
CONFIG_VALID_COUNT=0
CONFIG_INVALID_COUNT=0
DISCOVERY_DONE=0
DISCOVERY_WARNINGS=()

_disc_trim() {
    local s=$1
    s=${s#"${s%%[![:space:]]*}"}
    s=${s%"${s##*[![:space:]]}"}
    printf '%s' "$s"
}

# Parse info.txt into MODULE_INFO_NAME and MODULE_INFO_DESC.
# Returns 1 if the file is empty (no non-empty line).
module_read_info() {
    local file=$1 line trimmed
    MODULE_INFO_NAME=""
    MODULE_INFO_DESC=""
    local -a desc_lines=()

    [[ -r $file ]] || return 1
    while IFS= read -r line || [[ -n $line ]]; do
        line=${line%$'\r'}
        trimmed=$(_disc_trim "$line")
        if [[ -z $MODULE_INFO_NAME ]]; then
            if [[ -n $trimmed ]]; then
                MODULE_INFO_NAME=$trimmed
            fi
            continue
        fi
        # Preserve internal blank lines but drop trailing ones.
        desc_lines+=("$trimmed")
    done < "$file"

    [[ -n $MODULE_INFO_NAME ]] || return 1

    # Strip trailing empty description lines.
    local i
    for (( i = ${#desc_lines[@]} - 1; i >= 0; i-- )); do
        if [[ -n ${desc_lines[i]} ]]; then
            break
        fi
        unset 'desc_lines[i]'
    done
    local joined=""
    for line in "${desc_lines[@]}"; do
        if [[ -z $joined ]]; then joined=$line; else joined+=$'\n'$line; fi
    done
    MODULE_INFO_DESC=$joined
    return 0
}

# Validate a module directory. Sets VALIDATION_REASON on failure.
# Returns 0 if valid, 1 otherwise.
module_validate_dir() {
    local dir=$1
    VALIDATION_REASON=""

    if [[ -L $dir ]]; then
        VALIDATION_REASON="module directory is a symbolic link"
        return 1
    fi
    if [[ ! -d $dir ]]; then
        VALIDATION_REASON="not a directory"
        return 1
    fi
    if [[ -L ${dir}/module.sh ]]; then
        VALIDATION_REASON="module.sh is a symbolic link"
        return 1
    fi
    if [[ ! -f ${dir}/module.sh ]]; then
        VALIDATION_REASON="missing module.sh"
        return 1
    fi
    if [[ ! -x ${dir}/module.sh ]]; then
        VALIDATION_REASON="module.sh is not executable"
        return 1
    fi
    if [[ -L ${dir}/info.txt ]]; then
        VALIDATION_REASON="info.txt is a symbolic link"
        return 1
    fi
    if [[ ! -f ${dir}/info.txt ]]; then
        VALIDATION_REASON="missing info.txt"
        return 1
    fi
    if [[ ! -r ${dir}/info.txt ]]; then
        VALIDATION_REASON="info.txt is not readable"
        return 1
    fi
    if [[ ! -s ${dir}/info.txt ]]; then
        VALIDATION_REASON="info.txt is empty"
        return 1
    fi
    if ! module_read_info "${dir}/info.txt"; then
        VALIDATION_REASON="info.txt has no non-empty content"
        return 1
    fi
    return 0
}

_disc_register_invalid() {
    local category=$1 name=$2 reason=$3
    local msg="Invalid module '${name}': ${reason}"
    DISCOVERY_WARNINGS+=("$msg")
    log_warning "$msg"
    if [[ $category == "install" ]]; then
        INSTALL_INVALID_COUNT=$((INSTALL_INVALID_COUNT + 1))
    elif [[ $category == "config" ]]; then
        CONFIG_INVALID_COUNT=$((CONFIG_INVALID_COUNT + 1))
    fi
}

_disc_register_valid() {
    local category=$1 dir=$2 name=$3 desc=$4
    if [[ $category == "install" ]]; then
        INSTALL_MODULE_DIRS+=("$dir")
        INSTALL_MODULE_NAMES+=("$name")
        INSTALL_MODULE_DESCS+=("$desc")
    else
        CONFIG_MODULE_DIRS+=("$dir")
        CONFIG_MODULE_NAMES+=("$name")
        CONFIG_MODULE_DESCS+=("$desc")
    fi
}

module_discover() {
    local modules_dir=${MODULES_DIR:-${RABBITBOOT_ROOT}/modules}

    INSTALL_MODULE_DIRS=(); INSTALL_MODULE_NAMES=(); INSTALL_MODULE_DESCS=()
    CONFIG_MODULE_DIRS=(); CONFIG_MODULE_NAMES=(); CONFIG_MODULE_DESCS=()
    INSTALL_VALID_COUNT=0; INSTALL_INVALID_COUNT=0
    CONFIG_VALID_COUNT=0; CONFIG_INVALID_COUNT=0
    DISCOVERY_WARNINGS=()

    if [[ -L $modules_dir ]]; then
        log_error "Modules directory is a symbolic link; refusing to scan it."
        DISCOVERY_WARNINGS+=("Modules directory is a symbolic link and was not scanned.")
        DISCOVERY_DONE=1
        return 1
    fi
    if [[ ! -d $modules_dir ]]; then
        log_error "Modules directory not found: ${modules_dir}"
        DISCOVERY_WARNINGS+=("Modules directory not found: ${modules_dir}")
        DISCOVERY_DONE=1
        return 1
    fi

    local -a entries=()
    local old_nullglob=0
    shopt -q nullglob && old_nullglob=1
    shopt -s nullglob
    entries=("${modules_dir}"/*)
    (( old_nullglob )) || shopt -u nullglob

    local entry base category
    for entry in "${entries[@]}"; do
        base=${entry##*/}

        # Only directories and symlinks to directories are candidates.
        if [[ ! -d $entry && ! -L $entry ]]; then
            continue
        fi

        category=""
        case $base in
            M_S_*)
                if [[ $base =~ ^M_S_[A-Za-z0-9][A-Za-z0-9_-]*$ ]]; then
                    category="install"
                else
                    _disc_register_invalid install "$base" "invalid module directory name"
                    continue
                fi ;;
            C_S_*)
                if [[ $base =~ ^C_S_[A-Za-z0-9][A-Za-z0-9_-]*$ ]]; then
                    category="config"
                else
                    _disc_register_invalid config "$base" "invalid module directory name"
                    continue
                fi ;;
            M_*|X_S_*|*_S_*)
                # Module-like name with an incorrect prefix.
                if [[ $base == C_* ]]; then
                    _disc_register_invalid config "$base" "incorrect module directory prefix"
                else
                    _disc_register_invalid install "$base" "incorrect module directory prefix"
                fi
                continue ;;
            *)
                # Unrelated directory (e.g. docs, hidden tooling): ignore silently.
                log_debug "Ignoring unrelated directory: ${base}"
                continue ;;
        esac

        if [[ -L $entry ]]; then
            _disc_register_invalid "$category" "$base" "module directory is a symbolic link"
            continue
        fi

        if module_validate_dir "$entry"; then
            local display_name=$MODULE_INFO_NAME desc=$MODULE_INFO_DESC
            _disc_register_valid "$category" "$entry" "$display_name" "$desc"
            log_info "Valid ${category} module: ${base} (${display_name})"
        else
            _disc_register_invalid "$category" "$base" "${VALIDATION_REASON:-validation failed}"
        fi
    done

    INSTALL_VALID_COUNT=${#INSTALL_MODULE_DIRS[@]}
    CONFIG_VALID_COUNT=${#CONFIG_MODULE_DIRS[@]}
    DISCOVERY_DONE=1

    log_info "Module discovery complete: INSTALL valid=${INSTALL_VALID_COUNT}, invalid=${INSTALL_INVALID_COUNT}; CONFIGURE valid=${CONFIG_VALID_COUNT}, invalid=${CONFIG_INVALID_COUNT}."
    return 0
}

module_discovery_display() {
    printf '\n'
    printf 'INSTALL:\n'
    printf 'Valid modules: %d\n' "$INSTALL_VALID_COUNT"
    printf 'Invalid modules: %d\n' "$INSTALL_INVALID_COUNT"
    printf '\n'
    printf 'CONFIGURE:\n'
    printf 'Valid modules: %d\n' "$CONFIG_VALID_COUNT"
    printf 'Invalid modules: %d\n' "$CONFIG_INVALID_COUNT"
    if (( INSTALL_VALID_COUNT == 0 )); then
        ui_warn "No valid INSTALL modules found."
    fi
    if (( CONFIG_VALID_COUNT == 0 )); then
        ui_warn "No valid CONFIGURE modules found."
    fi
    local w
    for w in "${DISCOVERY_WARNINGS[@]}"; do
        ui_warn "Warning: ${w}"
    done
}
