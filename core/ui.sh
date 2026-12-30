#!/usr/bin/env bash
# shellcheck disable=SC2034
# ui.sh - Reusable terminal UI helpers for RabbitBoot.
# Color sequences are only emitted when stdout is an interactive color terminal.
# Logs never receive color sequences (logger.sh uses plain text only).

[[ -n ${_RABBITBOOT_UI_LOADED:-} ]] && return 0
_RABBITBOOT_UI_LOADED=1

UI_COLOR=0

ui_init() {
    UI_COLOR=0
    if [[ -t 1 && ${TERM:-dumb} != "dumb" && -z ${NO_COLOR:-} ]]; then
        UI_COLOR=1
    fi
}

ui_red()    { if (( UI_COLOR )); then printf '\033[31m%s\033[0m' "$*"; else printf '%s' "$*"; fi; }
ui_green()  { if (( UI_COLOR )); then printf '\033[32m%s\033[0m' "$*"; else printf '%s' "$*"; fi; }
ui_yellow() { if (( UI_COLOR )); then printf '\033[33m%s\033[0m' "$*"; else printf '%s' "$*"; fi; }
ui_blue()   { if (( UI_COLOR )); then printf '\033[34m%s\033[0m' "$*"; else printf '%s' "$*"; fi; }
ui_cyan()   { if (( UI_COLOR )); then printf '\033[36m%s\033[0m' "$*"; else printf '%s' "$*"; fi; }

ui_info()    { ui_cyan   "$*"; printf '\n'; }
ui_success() { ui_green  "$*"; printf '\n'; }
ui_warn()    { ui_yellow "$*"; printf '\n'; }
ui_error()   { ui_red    "[ERROR] $*"; printf '\n'; }

ui_line() {
    local char=${1:--} width=${2:-50}
    local out="" i
    for (( i = 0; i < width; i++ )); do out+=$char; done
    printf '%s\n' "$out"
}

ui_blank() { printf '\n'; }

# Print a centered heading line with surrounding '=' rule.
ui_title() {
    local text=$1 width=50 pad left right
    pad=$(( (width - ${#text}) / 2 ))
    (( pad < 0 )) && pad=0
    left=$(( pad ))
    right=$(( width - ${#text} - left ))
    (( right < 0 )) && right=0
    printf '\n'
    ui_line '=' "$width"
    printf '%*s%s%*s\n' "$left" "" "$text" "$right" ""
    ui_line '=' "$width"
}

# Verify the UI module behaves when stdout is not a terminal (no ANSI codes).
ui_is_color_enabled() {
    (( UI_COLOR )) && return 0
    return 1
}

# ---------------------------------------------------------------------------
# Loading indicators
# ---------------------------------------------------------------------------
SPINNER_PID=""
SPINNER_ACTIVE=0

ui_spinner_supported() {
    [[ -t 2 && ${TERM:-dumb} != "dumb" && -z ${NO_COLOR:-} ]]
}

start_spinner() {
    local msg=${1:-Working}
    stop_spinner

    if ! ui_spinner_supported; then
        # Non-interactive output: no animation and no extra message.
        SPINNER_ACTIVE=0
        return 0
    fi

    (
        trap 'exit 0' INT TERM
        local frames=('|' '/' '-' "\\") i=0
        while :; do
            printf '\r\033[K%s %s' "${frames[i]}" "$msg" >&2
            i=$(( (i + 1) % 4 ))
            sleep 0.1
        done
    ) &
    SPINNER_PID=$!
    SPINNER_ACTIVE=1
    return 0
}

stop_spinner() {
    if [[ -n ${SPINNER_PID:-} ]]; then
        kill "$SPINNER_PID" 2>/dev/null || true
        wait "$SPINNER_PID" 2>/dev/null || true
        SPINNER_PID=""
    fi
    if (( ${SPINNER_ACTIVE:-0} == 1 )); then
        printf '\r\033[K' >&2
    fi
    SPINNER_ACTIVE=0
}
