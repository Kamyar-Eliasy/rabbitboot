#!/usr/bin/env bash
# shellcheck disable=SC2034
# validator.sh - Input validation for RabbitBoot user selections.
# Pure string/regex/array processing; no eval, no command substitution on user data.

[[ -n ${_RABBITBOOT_VALIDATOR_LOADED:-} ]] && return 0
_RABBITBOOT_VALIDATOR_LOADED=1

# Selection parsing results:
#   SELECTION_MODE = exit | help | run | invalid
#   SELECTION_IDS  = module IDs (1-based, order preserved)
#   SELECTION_HELP_ID = module ID for help
#   SELECTION_ERROR = error message when invalid
MAX_INPUT_LEN=${MAX_INPUT_LEN:-128}
SELECTION_MODE="invalid"
SELECTION_IDS=()
SELECTION_HELP_ID=""
SELECTION_ERROR=""

# Returns 0 if the string is a positive integer without leading zeros.
validator_is_positive_id() {
    [[ $1 =~ ^[1-9][0-9]*$ ]]
}

# Return 0 if decimal string $1 is greater than non-negative integer $2.
# Works purely on digit lengths and lexicographic comparison; never converts
# $1 to a Bash integer, so arbitrarily long numeric input cannot overflow.
validator_id_exceeds() {
    local id=$1 max=$2 max_str
    max_str=$(printf '%s' "$max")
    if (( ${#id} > ${#max_str} )); then
        return 0
    fi
    if (( ${#id} < ${#max_str} )); then
        return 1
    fi
    [[ $id > $max_str ]]
}

# Parse and validate user input. Returns 0 if valid, 1 if invalid.
parse_selection() {
    local input=$1
    MAX_INPUT_LEN=${MAX_INPUT_LEN:-128}
SELECTION_MODE="invalid"
    SELECTION_IDS=()
    SELECTION_HELP_ID=""
    SELECTION_ERROR=""

    local trimmed=${input//[[:space:]]/}
    if [[ -z $trimmed ]]; then
        SELECTION_ERROR="Empty input. Enter a module number, e.g. 1, or 0 to exit."
        return 1
    fi
    if (( ${#input} > MAX_INPUT_LEN )); then
        SELECTION_ERROR="Input is too long (maximum ${MAX_INPUT_LEN} characters)."
        return 1
    fi
    if [[ $input =~ [[:space:]] ]]; then
        SELECTION_ERROR="Input must not contain spaces."
        return 1
    fi

    if [[ $input == "0" ]]; then
        SELECTION_MODE="exit"
        return 0
    fi

    # Help requests: <id>_help
    if [[ $input == *help* || $input == *_* ]]; then
        if [[ $input =~ ^([0-9]+)_help$ ]]; then
            local hid=${BASH_REMATCH[1]}
            if ! validator_is_positive_id "$hid"; then
                SELECTION_ERROR="Invalid module ID '${hid}' in help request."
                return 1
            fi
            # Compare by length/lexicographically BEFORE any arithmetic
            # conversion so very long IDs cannot overflow Bash integers.
            if validator_id_exceeds "$hid" "$MENU_COUNT"; then
                SELECTION_ERROR="Module ID '${hid}' does not exist. Valid IDs are 1-${MENU_COUNT}."
                return 1
            fi
            SELECTION_MODE="help"
            SELECTION_HELP_ID=$((10#$hid))
            return 0
        fi
        SELECTION_ERROR="Invalid help syntax. Use: <module-id>_help (for example: 1_help)."
        return 1
    fi

    if [[ $input == *[!0-9.]* ]]; then
        SELECTION_ERROR="Invalid characters. Use numbers separated by dots, e.g. 1.2.3."
        return 1
    fi
    if [[ $input == .* || $input == *. || $input == *..* ]]; then
        SELECTION_ERROR="Invalid separator usage. Use single dots between module numbers, e.g. 1.2.3."
        return 1
    fi

    local -a parts=()
    IFS='.' read -r -a parts <<< "$input"

    local -A seen=()
    local part num
    for part in "${parts[@]}"; do
        if [[ ! $part =~ ^(0|[1-9][0-9]*)$ ]]; then
            SELECTION_ERROR="Invalid module ID '${part}'."
            return 1
        fi
        if [[ $part == "0" ]]; then
            SELECTION_ERROR="Exit (0) cannot be combined with module selections."
            return 1
        fi
        # Reject IDs whose digit count cannot correspond to an existing module
        # (and overly long ones) before converting with $((10#$part)).
        if validator_id_exceeds "$part" "$MENU_COUNT"; then
            local shown=$part
            (( ${#shown} > 12 )) && shown="${shown:0:9}..."
            SELECTION_ERROR="Module ID ${shown} does not exist. Valid IDs are 1-${MENU_COUNT}."
            return 1
        fi
        num=$((10#$part))
        # Length/lexicographic check first: safe for arbitrarily long digits.
        if validator_id_exceeds "$part" "$MENU_COUNT"; then
            local shown=$part
            (( ${#shown} > 12 )) && shown="${shown:0:9}..."
            SELECTION_ERROR="Module ID ${shown} does not exist. Valid IDs are 1-${MENU_COUNT}."
            return 1
        fi
        if [[ -n ${seen[$num]:-} ]]; then
            SELECTION_ERROR="Duplicate module ID ${num}."
            return 1
        fi
        seen[$num]=1
        SELECTION_IDS+=("$num")
    done

    SELECTION_MODE="run"
    return 0
}
