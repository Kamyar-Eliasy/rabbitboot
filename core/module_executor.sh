#!/usr/bin/env bash
# module_executor.sh - Execute selected modules sequentially with protected output capture.
# Modules are trusted executable code; they are not sandboxed.

[[ -n ${_RABBITBOOT_EXECUTOR_LOADED:-} ]] && return 0
_RABBITBOOT_EXECUTOR_LOADED=1

MODULE_RUNS=()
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
        MODULE_RUNS+=("${id}|${name}|1|missing")
        MODULE_FAILURES=$((MODULE_FAILURES + 1))
        return 1
    fi
    if [[ -L ${dir}/module.sh || ! -f ${dir}/module.sh || ! -x ${dir}/module.sh ]]; then
        log_error "Module ${id} (${name}) failed pre-flight validation (module.sh missing or not executable)."
        ui_error "Module '${name}' is invalid or missing module.sh."
        MODULE_RUNS+=("${id}|${name}|1|invalid")
        MODULE_FAILURES=$((MODULE_FAILURES + 1))
        return 1
    fi
    if [[ -L ${dir}/info.txt || ! -r ${dir}/info.txt ]]; then
        log_error "Module ${id} (${name}) failed pre-flight validation (info.txt not readable)."
        ui_error "Module '${name}' has unreadable info.txt."
        MODULE_RUNS+=("${id}|${name}|1|invalid")
        MODULE_FAILURES=$((MODULE_FAILURES + 1))
        return 1
    fi

    # Ensure the capture directory exists (lazy, kept until cleanup).
    if [[ -z $CAPTURE_DIR || ! -d $CAPTURE_DIR ]]; then
        if ! executor_init_capture_dir; then
            ui_error "Cannot prepare a secure output file for module '${name}'."
            MODULE_RUNS+=("${id}|${name}|1|capture-error")
            MODULE_FAILURES=$((MODULE_FAILURES + 1))
            return 1
        fi
    fi

    local out_file="${CAPTURE_DIR}/module_${id}.out"
    local err_file="${CAPTURE_DIR}/module_${id}.err"
    ( umask 077; : > "$out_file" && : > "$err_file" ) 2>/dev/null || {
        log_error "Cannot create output capture files for module ${id} (${name})."
        ui_error "Cannot create output capture files for module '${name}'."
        MODULE_RUNS+=("${id}|${name}|1|capture-error")
        MODULE_FAILURES=$((MODULE_FAILURES + 1))
        return 1
    }
    chmod 600 -- "$out_file" "$err_file" 2>/dev/null || true

    log_info "Module execution started: ${name} (id=${id}, dir=${dir})"
    ui_info "Running module: ${name} ..."
    start_spinner "Running ${name}"

    local rc=0
    # stdout and stderr are captured separately into protected files.
    ( cd -- "$dir" || exit 1; exec ./module.sh ) >"$out_file" 2>"$err_file" || rc=$?

    stop_spinner

    # Protected output: never printed in the interactive menu.
    log_info "Module execution finished: ${name} (id=${id}) exit_code=${rc}"

    if (( rc == 0 )); then
        ui_success "  [SUCCESS] ${name} (exit code 0)"
        MODULE_RUNS+=("${id}|${name}|0|${out_file}|${err_file}")
    else
        log_error "Module failed: ${name} (id=${id}) exit_code=${rc}"
        ui_error "  [FAILED] ${name} (exit code ${rc})"
        MODULE_RUNS+=("${id}|${name}|${rc}|${out_file}|${err_file}")
        MODULE_FAILURES=$((MODULE_FAILURES + 1))
    fi
    ui_info "  Captured stdout (protected, mode 600): ${out_file}"
    ui_info "  Captured stderr (protected, mode 600): ${err_file}"
    printf '\n'
    return "$rc"
}

# Execute a list of module IDs sequentially; failures do not stop the remaining ones.
execute_module_list() {
    local id rc
    local -a results=()
    MODULE_RUNS=()
    MODULE_FAILURES=0

    for id in "$@"; do
        rc=0
        log_info "Executing selected module ID ${id}."
        execute_module_by_id "$id" || rc=$?
        results+=("${id}:${rc}")
    done

    printf 'Execution summary:\n'
    local entry
    for entry in "${MODULE_RUNS[@]}"; do
        local run_id run_name run_rc
        IFS='|' read -r run_id run_name run_rc _ <<< "$entry"
        if [[ $run_rc == "0" ]]; then
            ui_success "  [${run_id}] ${run_name}: success"
        else
            ui_error "  [${run_id}] ${run_name}: failed (exit ${run_rc})"
        fi
    done
    if (( MODULE_FAILURES == 0 )); then
        log_success "All selected modules completed successfully."
    else
        log_warning "${MODULE_FAILURES} selected module(s) failed."
    fi
    printf '\n'
    return 0
}
