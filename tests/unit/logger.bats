#!/usr/bin/env bats
# Unit tests: logging system and permissions.

load ../test_helper

setup() {
    setup_rabbitboot_env
}

teardown() {
    teardown_rabbitboot_env
}

@test "logger creates a new uniquely named log file per session" {
    logger_init "$TEST_ROOT"
    [ -n "$LOG_FILE" ]
    local first=$LOG_FILE
    [[ $first == */logs/RabbitBoot_????-??-??_??-??-??*.log ]]
    [ -f "$LOG_FILE" ]
    [ ! -L "$LOG_FILE" ]

    logger_init "$TEST_ROOT"
    [ "$LOG_FILE" != "$first" ]
    [ -f "$first" ]
    [ -f "$LOG_FILE" ]
}

@test "log entries contain timestamp, level and message" {
    logger_init "$TEST_ROOT"
    log_info "hello world"
    log_success "great"
    log_warning "careful"
    log_error "boom"
    log_debug "detail"

    run cat "$LOG_FILE"
    [ "$status" -eq 0 ]
    local lines=()
    mapfile -t lines <<< "$output"
    [ "${#lines[@]}" -eq 5 ]
    [[ ${lines[0]} =~ ^\[[0-9]{4}-[0-9]{2}-[0-9]{2}\ [0-9]{2}:[0-9]{2}:[0-9]{2}\]\ \[INFO\]\ hello\ world$ ]]
    [[ ${lines[1]} == *"[SUCCESS] great" ]]
    [[ ${lines[2]} == *"[WARNING] careful" ]]
    [[ ${lines[3]} == *"[ERROR] boom" ]]
    [[ ${lines[4]} == *"[DEBUG] detail" ]]
}

@test "logs contain no ANSI color escape sequences" {
    logger_init "$TEST_ROOT"
    log_info "plain message"
    run cat -v "$LOG_FILE"
    [[ $output != *'^['* ]]
}

@test "logger does not overwrite existing log files" {
    logger_init "$TEST_ROOT"
    local first=$LOG_FILE
    printf 'existing content\n' > "$first"
    # Force the same-second suffix path by initializing repeatedly.
    local i
    for i in 1 2 3; do logger_init "$TEST_ROOT"; done
    [ "$(cat "$first")" = "existing content" ]
}

@test "non-root user gets an explicit security warning instead of false claims" {
    if [ "$(id -u)" -eq 0 ]; then
        skip "This test verifies non-root behavior"
    fi
    chmod 755 "$TEST_ROOT/logs"
    logger_init "$TEST_ROOT"
    [ "$LOG_SECURITY_OK" -eq 0 ]
    [[ $LOG_SECURITY_WARNING == *"non-root"* ]]
    [[ $LOG_SECURITY_WARNING == *"NOT guaranteed"* ]]
    # Log file created by non-root is not writable by group/others.
    local mode
    mode=$(stat -c '%a' "$LOG_FILE")
    [ "$mode" = "600" ]
}

@test "log file is owner-writable and readable by owner" {
    logger_init "$TEST_ROOT"
    [ -r "$LOG_FILE" ]
    [ -w "$LOG_FILE" ]
}

@test "symlinked log directory is refused" {
    rm -rf "$TEST_ROOT/logs"
    ln -s "$TEST_ROOT/elsewhere" "$TEST_ROOT/logs"
    mkdir -p "$TEST_ROOT/elsewhere"
    logger_init "$TEST_ROOT" || true
    [ -z "$LOG_FILE" ]
    [ ! -e "$TEST_ROOT/elsewhere/RabbitBoot_$(date '+%Y-%m-%d')" ]
    [[ $LOG_SECURITY_WARNING == *"symbolic link"* ]]
}

@test "writes are refused after log file is replaced by a symlink" {
    logger_init "$TEST_ROOT"
    local real=$LOG_FILE
    rm -f "$LOG_FILE"
    local target="$TEST_ROOT/target.txt"
    : > "$target"
    ln -s "$target" "$real"

    logger_write INFO "should not be written" || true
    [ ! -s "$target" ]
    [ "$LOG_FILE_READY" -eq 0 ]
}

@test "logger_write does not print to stdout" {
    logger_init "$TEST_ROOT"
    run logger_write INFO "silent"
    [ "$status" -eq 0 ]
    [ -z "$output" ]
}
