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
    [[ $out == *"[2] Two: failed (exit 3)"* ]]
    [[ $out == *"[3] Three: success"* ]]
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
