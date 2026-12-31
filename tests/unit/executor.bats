#!/usr/bin/env bats
# Unit tests: module execution, output capture, cleanup.

load ../test_helper

setup() {
    setup_rabbitboot_env
    MARKER="$TEST_ROOT/order.marker"
    export MARKER
    export SECRET_TOKEN="do-not-leak-this-value"
}

teardown() {
    teardown_rabbitboot_env
}

# Create a module that reports a standardized result through RABBITBOOT_RESULT_FILE.
make_result_module() {
    local name=$1 display=$2 status=$3 exit_code=${4:-0} action=${5:-} reason=${6:-}
    make_module "$name" "$display" "desc" "$exit_code"
    local dir="$MODULES_DIR/$name"
    {
        printf '#!/usr/bin/env bash\n'
        printf 'TEST_RESULT_STATUS=%q\n' "$status"
        printf 'TEST_RESULT_ACTION=%q\n' "$action"
        printf 'TEST_RESULT_REASON=%q\n' "$reason"
        printf 'TEST_RESULT_EXIT=%q\n' "$exit_code"
        cat <<'EOF'
result_file=${RABBITBOOT_RESULT_FILE:-}
if [[ -n $result_file ]]; then
    {
        printf 'status=%s\n' "$TEST_RESULT_STATUS"
        [[ -n $TEST_RESULT_ACTION ]] && printf 'action=%s\n' "$TEST_RESULT_ACTION"
        [[ -n $TEST_RESULT_REASON ]] && printf 'reason=%s\n' "$TEST_RESULT_REASON"
    } > "$result_file"
fi
exit "$TEST_RESULT_EXIT"
EOF
    } > "$dir/module.sh"
    chmod +x "$dir/module.sh"
}

@test "module execution success reports status and hides raw output" {
    make_module M_S_ok "OK Module" "desc" 0 "$MARKER"
    module_discover
    menu_build_map

    run execute_module_by_id 1
    [ "$status" -eq 0 ]
    [[ $output == *"OK Module"* ]]
    [[ $output == *"SUCCESS"* ]]
    [[ $output == *"exit code 0"* ]]
    [[ $output != *"SECRET_TOKEN"* ]]
    [[ $output != *"output of M_S_ok"* ]]
    [ -f "$MARKER" ]
}

@test "captured output is stored privately and contains module output" {
    make_module M_S_ok "OK Module" "desc" 0 "$MARKER"
    module_discover
    menu_build_map

    execute_module_by_id 1 >/dev/null
    local entry=${MODULE_RUNS[0]}
    local out_file
    out_file=$(printf '%s' "$entry" | cut -d'|' -f4)
    local err_file
    err_file=$(printf '%s' "$entry" | cut -d'|' -f5)
    [ -f "$out_file" ]
    [ -f "$err_file" ]
    [[ $(cat "$out_file") == *"output of M_S_ok"* ]]
    [[ $(cat "$out_file") != *"SECRET_TOKEN"* ]]
    [[ $(cat "$err_file") == *"SECRET_TOKEN"* ]]
    [ "$(stat -c '%a' "$out_file")" = "600" ]
    [ "$(stat -c '%a' "$err_file")" = "600" ]
    [ "$(stat -c '%a' "$CAPTURE_DIR/module_1.result")" = "600" ]
    [ "$(stat -c '%a' "$CAPTURE_DIR")" = "700" ]
}

@test "stdout and stderr are captured in separate files" {
    make_module M_S_ok "OK Module" "desc" 0 "$MARKER"
    module_discover
    menu_build_map
    execute_module_by_id 1 >/dev/null
    local err_file
    err_file=$(printf '%s' "${MODULE_RUNS[0]}" | cut -d'|' -f5)
    grep -q "output of M_S_ok" "$CAPTURE_DIR/module_1.out"
    ! grep -q "SECRET_TOKEN" "$CAPTURE_DIR/module_1.out"
    grep -q "SECRET_TOKEN" "$err_file"
    ! grep -q "output of M_S_ok" "$err_file"
}

@test "retention policy prunes old capture directories beyond the keep limit" {
    mkdir -p "$TMP_DIR/module-run.old1" "$TMP_DIR/module-run.old2" "$TMP_DIR/module-run.old3"
    touch -d '3 days ago' "$TMP_DIR/module-run.old1"
    touch -d '2 days ago' "$TMP_DIR/module-run.old2"
    touch -d '1 day ago' "$TMP_DIR/module-run.old3"
    export RABBITBOOT_KEEP_RUNS=2

    executor_init_capture_dir
    local count
    count=$(find "$TMP_DIR" -maxdepth 1 -type d -name 'module-run.*' | wc -l)
    [ "$count" -le 2 ]
    [ -d "$CAPTURE_DIR" ]
    [ ! -d "$TMP_DIR/module-run.old1" ]
    [ ! -d "$TMP_DIR/module-run.old2" ]
}

@test "module failure returns non-zero exit code and is displayed" {
    make_module M_S_fail "Failing Module" "desc" 7 "$MARKER"
    module_discover
    menu_build_map

    local rc=0 out=""
    execute_module_by_id 1 > "$TEST_ROOT/out.txt" 2>&1 || rc=$?
    out=$(cat "$TEST_ROOT/out.txt")
    [ "$rc" -eq 7 ]
    [[ $out == *"FAILED"* ]]
    [[ $out == *"exit code 7"* ]]
    [ "${MODULE_FAILURES}" -eq 1 ]
}

@test "multiple modules execute sequentially in entered order" {
    make_module M_S_one "One" "desc" 0 "$MARKER"
    make_module M_S_two "Two" "desc" 0 "$MARKER"
    make_module C_S_three "Three" "desc" 0 "$MARKER"
    module_discover
    menu_build_map

    run execute_module_list 3 1 2
    [ "$status" -eq 0 ]
    [ "$(cat "$MARKER")" = $'C_S_three\nM_S_one\nM_S_two' ]
    [ "${MODULE_FAILURES}" -eq 0 ]
    [[ $output == *"Total Modules: 3"* ]]
    [[ $output == *"Successful:    3"* ]]
    [[ $output == *"Failed:        0"* ]]
}

@test "summary distinguishes already installed from newly installed" {
    make_result_module M_S_old "Old Package" "already_installed" 0 "No installation required."
    make_result_module M_S_new "New Package" "installed" 0 "Package installation completed."
    module_discover
    menu_build_map

    # IDs are alphabetical by module directory: 1=New Package, 2=Old Package.
    # Execute Old first to verify summary order follows execution order.
    local out="" rc=0
    execute_module_list 2 1 > "$TEST_ROOT/out.txt" 2>&1 || rc=$?
    out=$(cat "$TEST_ROOT/out.txt")
    [ "$rc" -eq 0 ]
    [[ $out == *"Execution Summary"* ]]
    [[ $out == *"Execution Summary"*"[1] Old Package"*"Status: Already Installed"*"Action: No installation required."*"[2] New Package"*"Status: Successfully Installed"*"Action: Package installation completed."* ]]
    [[ $out == *"Total Modules: 2"* ]]
    [[ $out == *"Successful:    2"* ]]
    [[ $out == *"Failed:        0"* ]]
    [[ $out != *"Status: Successfully Completed"* ]]
    [ "${MODULE_FAILURES}" -eq 0 ]
    [ "${MODULE_RESULT_STATUS[0]}" = "already_installed" ]
    [ "${MODULE_RESULT_STATUS[1]}" = "installed" ]
    [ "${MODULE_RESULT_ACTION[0]}" = "No installation required." ]
    [ "${MODULE_RESULT_ACTION[1]}" = "Package installation completed." ]
}

@test "summary reports multiple different outcomes with correct counts and order" {
    make_result_module M_S_one "First Module" "completed" 0
    make_result_module M_S_two "Second Module" "failed" 1 "" "Package installation failed."
    make_result_module C_S_three "Third Module" "installed" 0 "Package installation completed."
    make_result_module C_S_four "Fourth Module" "configured" 0 "Configuration completed."
    module_discover
    menu_build_map

    # IDs are alphabetical by directory: 1=First, 2=Second, 3=Fourth, 4=Third.
    local out="" rc=0
    execute_module_list 1 2 4 3 > "$TEST_ROOT/out.txt" 2>&1 || rc=$?
    out=$(cat "$TEST_ROOT/out.txt")
    [ "$rc" -eq 0 ]
    [[ $out == *"Execution Summary"*"[1] First Module"*"Status: Successfully Completed"*"[2] Second Module"*"Status: Failed"*"Reason: Package installation failed."*"[3] Third Module"*"Status: Successfully Installed"*"[4] Fourth Module"*"Status: Successfully Configured"* ]]
    [[ $out == *"Total Modules: 4"* ]]
    [[ $out == *"Successful:    3"* ]]
    [[ $out == *"Failed:        1"* ]]
    [ "${MODULE_FAILURES}" -eq 1 ]
    [ "${MODULE_RESULT_STATUS[0]}" = "completed" ]
    [ "${MODULE_RESULT_STATUS[1]}" = "failed" ]
    [ "${MODULE_RESULT_STATUS[2]}" = "installed" ]
    [ "${MODULE_RESULT_STATUS[3]}" = "configured" ]
    [ "${MODULE_RESULT_REASON[1]}" = "Package installation failed." ]
    [ "${MODULE_RESULT_ACTION[2]}" = "Package installation completed." ]
    [ "${MODULE_RESULT_ACTION[3]}" = "Configuration completed." ]
}

@test "modules without detailed results fall back to exit-code status" {
    make_module M_S_ok "Plain Success" "desc" 0 "$MARKER"
    make_module M_S_bad "Plain Failure" "desc" 4 "$MARKER"
    module_discover
    menu_build_map

    # IDs are alphabetical by directory: 1=Plain Failure, 2=Plain Success.
    local out="" rc=0
    execute_module_list 2 1 > "$TEST_ROOT/out.txt" 2>&1 || rc=$?
    out=$(cat "$TEST_ROOT/out.txt")
    [ "$rc" -eq 0 ]
    [[ $out == *"[1] Plain Success"*"Status: Successfully Completed"* ]]
    [[ $out == *"[2] Plain Failure"*"Status: Failed"*"Reason: Module exited with code 4."* ]]
    [[ $out == *"Total Modules: 2"* ]]
    [[ $out == *"Successful:    1"* ]]
    [[ $out == *"Failed:        1"* ]]
    [ "${MODULE_RESULT_STATUS[0]}" = "completed" ]
    [ "${MODULE_RESULT_STATUS[1]}" = "failed" ]
    [ "${MODULE_RESULT_REASON[1]}" = "Module exited with code 4." ]
    [ "${MODULE_FAILURES}" -eq 1 ]
}

@test "invalid module result status falls back to exit-code status" {
    make_result_module M_S_weird "Weird Module" "bogus" 0 "" "ignored reason"
    module_discover
    menu_build_map

    local out="" rc=0
    execute_module_list 1 > "$TEST_ROOT/out.txt" 2>&1 || rc=$?
    out=$(cat "$TEST_ROOT/out.txt")
    [ "$rc" -eq 0 ]
    [[ $out == *"Status: Successfully Completed"* ]]
    [[ $out != *"bogus"* ]]
    [[ $out != *"ignored reason"* ]]
    [ "${MODULE_RESULT_STATUS[0]}" = "completed" ]
    [ -z "${MODULE_RESULT_REASON[0]}" ]
}

@test "failed module does not stop remaining modules and execution returns to caller" {
    make_module M_S_one "One" "desc" 0 "$MARKER"
    make_module M_S_two "Two" "desc" 3 "$MARKER"
    make_module C_S_three "Three" "desc" 0 "$MARKER"
    module_discover
    menu_build_map

    local out="" rc=0
    execute_module_list 1 2 3 > "$TEST_ROOT/out.txt" 2>&1 || rc=$?
    out=$(cat "$TEST_ROOT/out.txt")
    [ "$rc" -eq 0 ]
    [ "$(cat "$MARKER")" = $'M_S_one\nM_S_two\nC_S_three' ]
    [ "${MODULE_FAILURES}" -eq 1 ]
    [[ $out == *"[1] One"*"Status: Successfully Completed"*"[2] Two"*"Status: Failed"*"Reason: Module exited with code 3."*"[3] Three"*"Status: Successfully Completed"* ]]
    [[ $out == *"Total Modules: 3"* ]]
    [[ $out == *"Successful:    2"* ]]
    [[ $out == *"Failed:        1"* ]]
}

@test "pre-flight validation catches module removed after discovery" {
    make_module M_S_gone "Gone Module" "desc" 0 "$MARKER"
    module_discover
    menu_build_map
    chmod -x "$MODULES_DIR/M_S_gone/module.sh"

    run execute_module_by_id 1
    [ "$status" -ne 0 ]
    [[ $output == *"invalid or missing module.sh"* ]]
    [ ! -e "$MARKER" ]
}

@test "cleanup removes ephemeral temp files and keeps captured output" {
    touch "$TMP_DIR/.rabbitboot-ephemeral.tmp"
    make_module M_S_ok "OK Module" "desc" 0 "$MARKER"
    module_discover
    menu_build_map
    execute_module_by_id 1 >/dev/null
    local out_file
    out_file=$(printf '%s' "${MODULE_RUNS[0]}" | cut -d'|' -f4)

    cleanup_run
    cleanup_run   # idempotent
    [ ! -e "$TMP_DIR/.rabbitboot-ephemeral.tmp" ]
    [ -f "$out_file" ]
}
