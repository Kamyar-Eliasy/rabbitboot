#!/usr/bin/env bats
# Unit tests: internet connectivity check, failure handling and retry flow.

load ../test_helper

setup() {
    setup_rabbitboot_env
    FAKE_BIN="$TEST_ROOT/fakebin"
    mkdir -p "$FAKE_BIN"
    # Ensure no real HTTP fallback can reach the network during tests.
    make_fake_cmd curl 1
    make_fake_cmd wget 1
}

teardown() {
    teardown_rabbitboot_env
}

@test "connectivity succeeds when ping succeeds" {
    make_fake_cmd ping 0
    PATH="$FAKE_BIN:/usr/bin:/bin" connectivity_check
    [ "$?" -eq 0 ]
}

@test "connectivity fails when ping returns failure" {
    make_fake_cmd ping 1
    local rc=0
    PATH="$FAKE_BIN:/usr/bin:/bin" connectivity_check || rc=$?
    [ "$rc" -ne 0 ]
    [[ $CONNECTIVITY_ERROR == *"no reply"* ]]
}

@test "connectivity treats ping exit code 2 as failure and still tries other targets" {
    make_fake_cmd ping 2
    local rc=0
    PATH="$FAKE_BIN:/usr/bin:/bin" connectivity_check || rc=$?
    [ "$rc" -ne 0 ]
    [[ $CONNECTIVITY_ERROR == *"no reply from ping targets"* ]]
}

@test "connectivity handles missing ping utility without crashing" {
    local rc=0
    PATH="$FAKE_BIN" connectivity_check || rc=$?
    [ "$rc" -ne 0 ]
    [[ $CONNECTIVITY_ERROR == *"ping utility not available"* ]]
}

@test "connectivity_ensure returns 0 immediately on success" {
    export FAKE_BIN
    run bash -c '
        source "'"$PROJECT_ROOT"'/tests/test_helper.bash"
        setup_rabbitboot_env
        make_fake_cmd ping 0
        export PATH="$FAKE_BIN:/usr/bin:/bin"
        connectivity_ensure
        rc=$?
        teardown_rabbitboot_env
        exit $rc
    '
    [ "$status" -eq 0 ]
    [[ $output == *"Internet connection available."* ]]
}

@test "connectivity failure shows retry/exit menu" {
    export FAKE_BIN
    run bash -c '
        source "'"$PROJECT_ROOT"'/tests/test_helper.bash"
        setup_rabbitboot_env
        make_fake_cmd ping 1
        export PATH="$FAKE_BIN:/usr/bin:/bin"
        printf "0\n" | connectivity_ensure
        rc=$?
        teardown_rabbitboot_env
        exit $rc
    '
    [ "$status" -eq 1 ]
    [[ $output == *"Internet connection unavailable."* ]]
    [[ $output == *"[1] Retry"* ]]
    [[ $output == *"[0] Exit"* ]]
}

@test "retry repeats the check and continues when connectivity is restored" {
    STATES="$BATS_TEST_TMPDIR/ping.state"
    mkdir -p "$FAKE_BIN"
    cat > "$FAKE_BIN/ping" <<EOF
#!/usr/bin/env bash
count_file="$STATES"
n=0
[ -f "\$count_file" ] && n=\$(cat "\$count_file")
n=\$((n + 1))
echo "\$n" > "\$count_file"
if (( n >= 5 )); then exit 0; else exit 1; fi
EOF
    chmod +x "$FAKE_BIN/ping"
    export FAKE_BIN

    run bash -c '
        source "'"$PROJECT_ROOT"'/tests/test_helper.bash"
        setup_rabbitboot_env
        export PATH="$FAKE_BIN:/usr/bin:/bin"
        printf "1\n" | connectivity_ensure
        rc=$?
        teardown_rabbitboot_env
        exit $rc
    '
    [ "$status" -eq 0 ]
    [[ $output == *"Internet connection unavailable."* ]]
    [[ $output == *"Internet connection available."* ]]
    [ "$(cat "$STATES")" = "5" ]
}

@test "retry logs retry attempts" {
    STATES="$BATS_TEST_TMPDIR/ping.state2"
    mkdir -p "$FAKE_BIN"
    cat > "$FAKE_BIN/ping" <<EOF
#!/usr/bin/env bash
count_file="$STATES"
n=0
[ -f "\$count_file" ] && n=\$(cat "\$count_file")
n=\$((n + 1))
echo "\$n" > "\$count_file"
if (( n >= 5 )); then exit 0; else exit 1; fi
EOF
    chmod +x "$FAKE_BIN/ping"
    export FAKE_BIN

    run bash -c '
        source "'"$PROJECT_ROOT"'/tests/test_helper.bash"
        setup_rabbitboot_env
        logger_init "$TEST_ROOT"
        export PATH="$FAKE_BIN:/usr/bin:/bin"
        printf "1\n" | connectivity_ensure
        rc=$?
        cat "$LOG_FILE"
        teardown_rabbitboot_env
        exit $rc
    '
    [ "$status" -eq 0 ]
    [[ $output == *"Connectivity check failed"* ]]
    [[ $output == *"Connectivity retry attempt 2"* ]]
    [[ $output == *"Connectivity check succeeded"* ]]
}

@test "invalid connectivity menu input is rejected and re-prompted" {
    export FAKE_BIN
    run bash -c '
        source "'"$PROJECT_ROOT"'/tests/test_helper.bash"
        setup_rabbitboot_env
        make_fake_cmd ping 1
        export PATH="$FAKE_BIN:/usr/bin:/bin"
        printf "x\n0\n" | connectivity_ensure
        rc=$?
        teardown_rabbitboot_env
        exit $rc
    '
    [ "$status" -eq 1 ]
    [[ $output == *"Invalid option"* ]]
    [[ $output == *"Exit"* ]]
}

@test "connectivity tries multiple ping targets and succeeds if any replies" {
    cat > "$FAKE_BIN/ping" <<'PPP'
#!/usr/bin/env bash
for arg in "$@"; do
    if [[ $arg == "1.1.1.1" ]]; then exit 0; fi
done
exit 1
PPP
    chmod +x "$FAKE_BIN/ping"
    local rc=0
    PATH="$FAKE_BIN:/usr/bin:/bin" connectivity_check || rc=$?
    [ "$rc" -eq 0 ]
    [ -z "$CONNECTIVITY_ERROR" ]
}

@test "connectivity falls back to HTTP when all ping targets fail" {
    cat > "$FAKE_BIN/ping" <<'PPP'
#!/usr/bin/env bash
exit 1
PPP
    chmod +x "$FAKE_BIN/ping"
    cat > "$FAKE_BIN/curl" <<'PPP'
#!/usr/bin/env bash
exit 0
PPP
    chmod +x "$FAKE_BIN/curl"
    local rc=0
    PATH="$FAKE_BIN:/usr/bin:/bin" connectivity_check || rc=$?
    [ "$rc" -eq 0 ]
    [ -z "$CONNECTIVITY_ERROR" ]
}

@test "connectivity uses custom target lists from environment" {
    cat > "$FAKE_BIN/ping" <<PPP
#!/usr/bin/env bash
printf '%s\\n' "\$*" >> "$TEST_ROOT/ping-args.txt"
for arg in "\$@"; do
    [[ \$arg == "example.test" ]] && exit 0
done
exit 1
PPP
    chmod +x "$FAKE_BIN/ping"
    local rc=0
    CONNECTIVITY_HOSTS="first.test example.test" PATH="$FAKE_BIN:/usr/bin:/bin" connectivity_check || rc=$?
    [ "$rc" -eq 0 ]
    grep -q "example.test" "$TEST_ROOT/ping-args.txt"
}
