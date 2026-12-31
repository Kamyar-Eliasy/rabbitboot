#!/usr/bin/env bash
# module_executor.sh - Execute selected modules sequentially with protected output capture.
# Modules are trusted executable code; they are not sandboxed.

[[ -n ${_RABBITBOOT_EXECUTOR_LOADED:-} ]] && return 0
_RABBITBOOT_EXECUTOR_LOADED=1

MODULE_RUNS=()
MODULE_RESULT_STATUS=()
MODULE_RESULT_ACTION=()
MODULE_RESULT_REASON=()
MODULE_FAILURES=0
CAPTURE_DIR=""

# Retention policy for captured module output directories.
# Keeps the newest RABBITBOOT_KEEP_RUNS (default 10) "module-run.*" directories
# under tmp/ and removes older ones. Only real directories created by RabbitBoot
# are considered; symlinks are never followed.
executor_prune_captures() {
    local tmp_root=$1
    local keep=${RABBITBOOT_KEEP_RUNS:-10}
    [[ $keep =~ ^[0-9]+$ ]] || keep=10
    (( keep < 1 )) && keep=1

    local -a dirs=()
    local d
    local old_nullglob=0
    shopt -q nullglob && old_nullglob=1
    shopt -s nullglob
    for d in "$tmp_root"/module-run.*; do
        if [[ -d $d && ! -L $d ]]; then
            dirs+=("$d")
        fi
    done
    (( old_nullglob )) || shopt -u nullglob

    if (( ${#dirs[@]} <= keep )); then
        return 0
    fi

    local sorted
    sorted=$(ls -1dt -- "${dirs[@]}" 2>/dev/null) || return 0
    local i=0
    while IFS= read -r d; do
        [[ -n $d ]] || continue
        i=$((i + 1))
        if (( i > keep )); then
            # Never delete the currently active capture directory.
            if [[ -n ${CAPTURE_DIR:-} && ( $d == "$CAPTURE_DIR" || $CAPTURE_DIR == "$d"/* ) ]]; then
                continue
            fi
            if [[ $d == "$tmp_root"/module-run.* && ! -L $d ]]; then
                rm -rf -- "$d" 2>/dev/null || true
                log_info "Pruned old module capture directory: ${d}"
            fi
        fi
    done <<< "$sorted"
    return 0
}

# Create a private (0700) directory for captured module output and apply
# the retention policy to older capture directories.
executor_init_capture_dir() {
    local tmp_root=${TMP_DIR:-${RABBITBOOT_ROOT}/tmp}
    if [[ -L $tmp_root ]]; then
        log_error "Temporary directory is a symlink; refusing to use it."
        return 1
    fi
    if [[ ! -d $tmp_root ]]; then
        mkdir -m 700 -- "$tmp_root" 2>/dev/null || {
            log_error "Cannot create temporary directory: ${tmp_root}"
            return 1
        }
    fi
    CAPTURE_DIR=$(umask 077; mktemp -d "${tmp_root}/module-run.XXXXXX" 2>/dev/null) || {
        CAPTURE_DIR=""
        log_error "Cannot create capture directory in ${tmp_root}."
        return 1
    }
    chmod 700 -- "$CAPTURE_DIR" 2>/dev/null || true
    executor_prune_captures "$tmp_root"
    return 0
}

# Valid standardized module result statuses.
executor_result_status_valid() {
    case ${1:-} in
        already_installed|installed|configured|completed|failed|skipped) return 0 ;;
        *) return 1 ;;
    esac
}

# Human-readable label for a standardized module result status.
executor_result_status_label() {
    case ${1:-} in
        already_installed) printf 'Already Installed' ;;
        installed) printf 'Successfully Installed' ;;
        configured) printf 'Successfully Configured' ;;
        completed) printf 'Successfully Completed' ;;
        failed) printf 'Failed' ;;
        skipped) printf 'Skipped' ;;
        *) printf 'Successfully Completed' ;;
    esac
}

_executor_add_run() {
    local entry=$1 status=$2 action=${3:-} reason=${4:-}
    MODULE_RUNS+=("$entry")
    MODULE_RESULT_STATUS+=("$status")
    MODULE_RESULT_ACTION+=("$action")
    MODULE_RESULT_REASON+=("$reason")
}

# Read a module-provided result file (simple key=value lines).
# Sets _EXEC_RESULT_STATUS, _EXEC_RESULT_ACTION and _EXEC_RESULT_REASON.
_executor_read_result_file() {
    local file=$1 line
    _EXEC_RESULT_STATUS=""
    _EXEC_RESULT_ACTION=""
    _EXEC_RESULT_REASON=""
    [[ -n $file && -f $file && ! -L $file && -r $file ]] || return 1

    while IFS= read -r line || [[ -n $line ]]; do
        line=${line%$'\r'}
        case $line in
            status=*)
                [[ -z $_EXEC_RESULT_STATUS ]] && _EXEC_RESULT_STATUS=${line#status=}
                ;;
            action=*)
                [[ -z $_EXEC_RESULT_ACTION ]] && _EXEC_RESULT_ACTION=${line#action=}
                ;;
            reason=*)
                [[ -z $_EXEC_RESULT_REASON ]] && _EXEC_RESULT_REASON=${line#reason=}
                ;;
        esac
    done < "$file"
    return 0
}

# Execute one module by menu ID. Displays only name/status/exit code/output path.
# Returns the module's exit code (or 1 on pre-flight failure).
execute_module_by_id() {
    local id=$1
    local idx=$((id - 1))
    local dir=${MENU_DIRS[idx]:-}
    local name=${MENU_NAMES[idx]:-Unknown}

    if [[ -z $dir || ! -d $dir || -L $dir ]]; then
        log_error "Module ${id} (${name}) is no longer available before execution."
        ui_error "Module '${name}' is no longer available."
        _executor_add_run "${id}|${name}|1|missing" failed "" "Module is no longer available."
        MODULE_FAILURES=$((MODULE_FAILURES + 1))
        return 1
    fi
    if [[ -L ${dir}/module.sh || ! -f ${dir}/module.sh || ! -x ${dir}/module.sh ]]; then
        log_error "Module ${id} (${name}) failed pre-flight validation (module.sh missing or not executable)."
        ui_error "Module '${name}' is invalid or missing module.sh."
        _executor_add_run "${id}|${name}|1|invalid" failed "" "Module is invalid or missing module.sh."
        MODULE_FAILURES=$((MODULE_FAILURES + 1))
        return 1
    fi
    if [[ -L ${dir}/info.txt || ! -r ${dir}/info.txt ]]; then
        log_error "Module ${id} (${name}) failed pre-flight validation (info.txt not readable)."
        ui_error "Module '${name}' has unreadable info.txt."
        _executor_add_run "${id}|${name}|1|invalid" failed "" "Module has unreadable info.txt."
        MODULE_FAILURES=$((MODULE_FAILURES + 1))
        return 1
    fi

    # Ensure the capture directory exists (lazy, kept until cleanup).
    if [[ -z $CAPTURE_DIR || ! -d $CAPTURE_DIR ]]; then
        if ! executor_init_capture_dir; then
            ui_error "Cannot prepare a secure output file for module '${name}'."
            _executor_add_run "${id}|${name}|1|capture-error" failed "" "Could not prepare protected output capture."
            MODULE_FAILURES=$((MODULE_FAILURES + 1))
            return 1
        fi
    fi

    local out_file="${CAPTURE_DIR}/module_${id}.out"
    local err_file="${CAPTURE_DIR}/module_${id}.err"
    local result_file="${CAPTURE_DIR}/module_${id}.result"
    ( umask 077; : > "$out_file" && : > "$err_file" && : > "$result_file" ) 2>/dev/null || {
        log_error "Cannot create output capture files for module ${id} (${name})."
        ui_error "Cannot create output capture files for module '${name}'."
        _executor_add_run "${id}|${name}|1|capture-error" failed "" "Could not prepare protected output capture."
        MODULE_FAILURES=$((MODULE_FAILURES + 1))
        return 1
    }
    chmod 600 -- "$out_file" "$err_file" "$result_file" 2>/dev/null || true

    log_info "Module execution started: ${name} (id=${id}, dir=${dir})"
    ui_info "Running module: ${name} ..."
    start_spinner "Running ${name}"

    local rc=0
    # stdout and stderr are captured separately into protected files.
    # Modules report their standardized outcome through RABBITBOOT_RESULT_FILE.
    (
        cd -- "$dir" || exit 1
        export RABBITBOOT_RESULT_FILE="$result_file"
        exec ./module.sh
    ) >"$out_file" 2>"$err_file" || rc=$?

    stop_spinner

    _executor_read_result_file "$result_file" || true
    local report_status="" report_action="" report_reason=""
    if executor_result_status_valid "${_EXEC_RESULT_STATUS:-}"; then
        report_status=$_EXEC_RESULT_STATUS
        report_action=${_EXEC_RESULT_ACTION:-}
        report_reason=${_EXEC_RESULT_REASON:-}
    else
        if (( rc == 0 )); then
            report_status="completed"
        else
            report_status="failed"
            report_reason="Module exited with code ${rc}."
        fi
    fi
    if (( rc != 0 )) && [[ $report_status != "failed" ]]; then
        report_status="failed"
        [[ -n $report_reason ]] || report_reason="Module exited with code ${rc}."
    fi
    if [[ $report_status == "failed" && -z $report_reason ]]; then
        if (( rc != 0 )); then
            report_reason="Module exited with code ${rc}."
        else
            report_reason="Module reported failure."
        fi
    fi

    # Protected output: never printed in the interactive menu.
    log_info "Module execution finished: ${name} (id=${id}) exit_code=${rc}"
    log_info "Module result: ${name} (id=${id}) status=${report_status}${report_action:+ action=${report_action}}${report_reason:+ reason=${report_reason}}"

    if [[ $report_status == "failed" ]]; then
        log_error "Module failed: ${name} (id=${id}) exit_code=${rc}"
        ui_error "  [FAILED] ${name} (exit code ${rc})"
        MODULE_FAILURES=$((MODULE_FAILURES + 1))
    else
        ui_success "  [SUCCESS] ${name} (exit code ${rc})"
    fi
    _executor_add_run "${id}|${name}|${rc}|${out_file}|${err_file}" "$report_status" "$report_action" "$report_reason"

    ui_info "  Captured stdout (protected, mode 600): ${out_file}"
    ui_info "  Captured stderr (protected, mode 600): ${err_file}"
    printf '\n'
    return "$rc"
}

# Print the detailed final execution report in deterministic execution order.
executor_print_summary() {
    local total=${#MODULE_RUNS[@]}
    local i entry run_name status action reason label
    local successful=0 failed=0 skipped=0
    local width=50 title="Execution Summary" pad

    printf '\n'
    ui_line '-' "$width"
    pad=$(( (width - ${#title}) / 2 ))
    (( pad < 0 )) && pad=0
    printf '%*s%s\n' "$pad" "" "$title"
    ui_line '-' "$width"
    printf '\n'

    for (( i = 0; i < total; i++ )); do
        entry=${MODULE_RUNS[i]:-}
        IFS='|' read -r _ run_name _ <<< "$entry"
        status=${MODULE_RESULT_STATUS[i]:-completed}
        action=${MODULE_RESULT_ACTION[i]:-}
        reason=${MODULE_RESULT_REASON[i]:-}
        label=$(executor_result_status_label "$status")

        printf '[%s] %s\n' "$((i + 1))" "$run_name"
        printf '    Status: '
        case $status in
            failed) ui_red "$label" ;;
            skipped) ui_yellow "$label" ;;
            *) ui_green "$label" ;;
        esac
        printf '\n'
        if [[ -n $action ]]; then
            printf '    Action: %s\n' "$action"
        fi
        if [[ -n $reason ]]; then
            printf '    Reason: %s\n' "$reason"
        fi
        printf '\n'

        case $status in
            failed) failed=$((failed + 1)) ;;
            skipped) skipped=$((skipped + 1)) ;;
            *) successful=$((successful + 1)) ;;
        esac
    done

    ui_line '-' "$width"
    printf 'Total Modules: %s\n' "$total"
    printf 'Successful:    %s\n' "$successful"
    printf 'Failed:        %s\n' "$failed"
    if (( skipped > 0 )); then
        printf 'Skipped:       %s\n' "$skipped"
    fi
    ui_line '-' "$width"
    printf '\n'
}

# Execute a list of module IDs sequentially; failures do not stop the remaining ones.
execute_module_list() {
    local id rc
    local -a results=()
    MODULE_RUNS=()
    MODULE_RESULT_STATUS=()
    MODULE_RESULT_ACTION=()
    MODULE_RESULT_REASON=()
    MODULE_FAILURES=0

    for id in "$@"; do
        rc=0
        log_info "Executing selected module ID ${id}."
        execute_module_by_id "$id" || rc=$?
        results+=("${id}:${rc}")
    done

    executor_print_summary
    if (( MODULE_FAILURES == 0 )); then
        log_success "All selected modules completed successfully."
    else
        log_warning "${MODULE_FAILURES} selected module(s) failed."
    fi
    return 0
}
