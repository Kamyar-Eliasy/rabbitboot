#!/usr/bin/env bash
# connectivity.sh - Internet connectivity check with multiple ping targets,
# HTTP fallback and retry/exit flow.

[[ -n ${_RABBITBOOT_CONNECTIVITY_LOADED:-} ]] && return 0
_RABBITBOOT_CONNECTIVITY_LOADED=1

CONNECTIVITY_HOSTS=${CONNECTIVITY_HOSTS:-"google.com cloudflare.com 1.1.1.1 8.8.8.8"}
CONNECTIVITY_HTTP_URLS=${CONNECTIVITY_HTTP_URLS:-"https://www.google.com/generate_204 https://1.1.1.1"}
CONNECTIVITY_TIMEOUT=${CONNECTIVITY_TIMEOUT:-5}

# Returns 0 if the internet is reachable, non-zero otherwise. Never crashes.
# Strategy:
#   1. Try ping to each configured host; any reply counts as success.
#   2. If ping is missing or all targets are unreachable (e.g. ICMP blocked),
#      fall back to HTTP(S) checks with curl or wget; any success counts.
connectivity_check() {
    local timeout=$CONNECTIVITY_TIMEOUT
    local -a hosts=() urls=()
    read -r -a hosts <<< "$CONNECTIVITY_HOSTS"
    read -r -a urls <<< "$CONNECTIVITY_HTTP_URLS"

    local host url
    local ping_available=0
    if command -v ping >/dev/null 2>&1; then
        ping_available=1
        for host in "${hosts[@]}"; do
            [[ -n $host ]] || continue
            if ping -c 1 -W "$timeout" "$host" >/dev/null 2>&1; then
                log_info "Connectivity check succeeded (ping ${host})."
                CONNECTIVITY_ERROR=""
                return 0
            fi
        done
        log_warning "Connectivity check: ping failed for all targets (${hosts[*]}); trying HTTP fallback."
    else
        log_warning "Connectivity check: ping utility is not available; trying HTTP fallback."
    fi

    if command -v curl >/dev/null 2>&1; then
        for url in "${urls[@]}"; do
            [[ -n $url ]] || continue
            if curl -fsS --max-time "$timeout" -o /dev/null "$url" >/dev/null 2>&1; then
                log_info "Connectivity check succeeded (HTTP ${url})."
                CONNECTIVITY_ERROR=""
                return 0
            fi
        done
    elif command -v wget >/dev/null 2>&1; then
        for url in "${urls[@]}"; do
            [[ -n $url ]] || continue
            if wget -q --timeout="$timeout" --tries=1 -O /dev/null "$url" >/dev/null 2>&1; then
                log_info "Connectivity check succeeded (HTTP ${url})."
                CONNECTIVITY_ERROR=""
                return 0
            fi
        done
    fi

    if (( ping_available )); then
        CONNECTIVITY_ERROR="no reply from ping targets (${hosts[*]}) and HTTP checks failed"
    else
        CONNECTIVITY_ERROR="ping utility not available and HTTP checks failed"
    fi
    log_warning "Connectivity check failed: ${CONNECTIVITY_ERROR}."
    return 1
}

# Block until connectivity is confirmed or the user exits.
# Returns 0 to continue, 1 if the user chose exit.
connectivity_ensure() {
    local attempt=0 input rc
    while :; do
        attempt=$((attempt + 1))
        if (( attempt > 1 )); then
            log_info "Connectivity retry attempt ${attempt}."
        fi
        ui_cyan "Checking internet connectivity..."
        start_spinner "Checking connectivity"
        connectivity_check
        rc=$?
        stop_spinner
        if (( rc == 0 )); then
            ui_success "Internet connection available."
            return 0
        fi

        printf '\n'
        ui_error "Internet connection unavailable."
        if [[ -n ${CONNECTIVITY_ERROR:-} ]]; then
            ui_warn "Details: ${CONNECTIVITY_ERROR}"
        fi
        printf '\n'
        printf ' [1] Retry\n'
        printf ' [0] Exit\n\n'

        input=""
        if ! IFS= read -r -p "Select an option: " input; then
            printf '\n'
            log_info "Input stream closed during connectivity prompt; exiting."
            return 1
        fi
        case $input in
            1)
                log_info "User selected retry for connectivity check."
                continue ;;
            0)
                log_info "User selected exit from connectivity prompt."
                return 1 ;;
            *)
                ui_error "Invalid option. Enter 1 to retry or 0 to exit."
                continue ;;
        esac
    done
}
