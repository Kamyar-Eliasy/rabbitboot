#!/usr/bin/env bats
# Integration tests: full RabbitBoot runs against isolated copies of the project.
# The host OS is never modified; modules are fake and only append to marker files.

load ../test_helper

setup() {
    WORK=$(mktemp -d "${TMPDIR:-/tmp}/rabbitboot-int.XXXXXX")
    mkdir -p "$WORK/app" "$WORK/fakebin"
    cp -r "$PROJECT_ROOT/core" "$WORK/app/core"
    cp "$PROJECT_ROOT/main.sh" "$WORK/app/main.sh"
    mkdir -p "$WORK/app/modules" "$WORK/app/logs" "$WORK/app/tmp"
    MARKER="$WORK/marker.txt"
    export MARKER

    # Fake ping -> success unless overridden by the test.
    cat > "$WORK/fakebin/ping" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
    chmod +x "$WORK/fakebin/ping"
    # HTTP fallback must not reach the real network during tests.
    printf '#!/usr/bin/env bash\nexit 1\n' > "$WORK/fakebin/curl"
    printf '#!/usr/bin/env bash\nexit 1\n' > "$WORK/fakebin/wget"
    chmod +x "$WORK/fakebin/curl" "$WORK/fakebin/wget"
    export PATH="$WORK/fakebin:$PATH"
}

teardown() {
    if [[ -n ${WORK:-} && -d ${WORK:-} && $WORK == *"/rabbitboot-int."* ]]; then
        rm -rf -- "$WORK"
    fi
}

add_module() {
    local name=$1 code=$2
    local dir="$WORK/app/modules/$name"
    mkdir -p "$dir"
    printf '%s Display\nDescription of %s\n' "$name" "$name" > "$dir/info.txt"
    cat > "$dir/module.sh" <<EOF
#!/usr/bin/env bash
printf '%s\\n' "$name" >> "$MARKER"
echo "secret-output-of-$name"
exit $code
EOF
    chmod +x "$dir/module.sh"
}

@test "refuses to start without root privileges and prints a sudo hint" {
    if [ "$(id -u)" -eq 0 ]; then
        skip "This test verifies non-root behavior"
    fi
    add_module M_S_one 0

    run bash -c 'printf "0\n" | "$1/main.sh"' _ "$WORK/app"
    [ "$status" -eq 1 ]
    [[ $output == *"root privileges are required"* ]]
    [[ $output == *"sudo"* ]]
    [[ $output != *"Linux Server Management"* ]]
    [[ $output != *"MAIN MENU"* ]]
    # No log or capture directory is created when startup is refused.
    [ -z "$(ls -A "$WORK/app/logs")" ]
    [ -z "$(ls -A "$WORK/app/tmp")" ]
    [ ! -e "$MARKER" ]
}

@test "full startup, help, invalid input, sequential run with failure, and exit" {
    add_module M_S_one 0
    add_module M_S_two 5
    add_module C_S_three 0

    run unshare -r bash -c 'printf "1_help\nbad input\n1.2.3\n0\n" | "$1/main.sh"' _ "$WORK/app"
    [ "$status" -eq 0 ]

    # Startup sequence shown once, no repetition after returning to menu.
    [ "$(grep -c 'Linux Server Management' <<< "$output")" -eq 1 ]
    [[ $output == *"SYSTEM INFORMATION"* ]]
    [[ $output == *"Package Manager:"* ]]
    [[ $output == *"INSTALL:"* ]]
    [[ $output == *"Valid modules: 2"* ]]
    [[ $output == *"CONFIGURE:"* ]]
    [[ $output == *"USAGE"* ]]
    [[ $output == *"MAIN MENU"* ]]

    # Help shown without executing the module.
    [[ $output == *"HELP - Module [1]"* ]]
    [[ $output == *"Description of M_S_one"* ]]

    # Invalid input rejected and menu re-rendered.
    [[ $output == *"Invalid"* ]]

    # Sequential execution with middle failure continues.
    [ "$(cat "$MARKER")" = $'M_S_one
M_S_two
C_S_three' ]
    [[ $output == *"[1] M_S_one Display: success"* ]]
    [[ $output == *"[2] M_S_two Display: failed (exit 5)"* ]]
    [[ $output == *"[3] C_S_three Display: success"* ]]

    # Raw module output is not shown in the UI.
    [[ $output != *"secret-output-of-M_S_one"* ]]

    # Log file created with all key events.
    local log
    log=$(ls "$WORK/app/logs"/RabbitBoot_*.log | head -n 1)
    [ -f "$log" ]
    grep -q "RabbitBoot starting" "$log"
    grep -q "Module discovery complete" "$log"
    grep -q "Connectivity check succeeded" "$log"
    grep -q "Help requested for module ID 1" "$log"
    grep -q "Module execution started: M_S_two Display" "$log"
    grep -q "exit_code=5" "$log"
    grep -q "RabbitBoot shutdown complete" "$log"
}

@test "connectivity failure blocks menu; exit option terminates cleanly" {
    printf '#!/usr/bin/env bash\nexit 1\n' > "$WORK/fakebin/ping"
    chmod +x "$WORK/fakebin/ping"
    add_module M_S_one 0

    run unshare -r bash -c 'printf "0\n" | "$1/main.sh"' _ "$WORK/app"
    [ "$status" -eq 0 ]
    [[ $output == *"Internet connection unavailable."* ]]
    [[ $output != *"MAIN MENU"* ]]
    [ ! -e "$MARKER" ]
}

@test "connectivity retry then continue to main menu" {
    cat > "$WORK/fakebin/ping" <<EOF
#!/usr/bin/env bash
STATE="$WORK/ping.count"
n=0
[ -f "\$STATE" ] && n=\$(cat "\$STATE")
n=\$((n + 1))
echo "\$n" > "\$STATE"
if (( n >= 5 )); then exit 0; else exit 1; fi
EOF
    chmod +x "$WORK/fakebin/ping"
    add_module M_S_one 0

    run unshare -r bash -c 'printf "1\n0\n" | "$1/main.sh"' _ "$WORK/app"
    [ "$status" -eq 0 ]
    [[ $output == *"Internet connection unavailable."* ]]
    [[ $output == *"Internet connection available."* ]]
    [[ $output == *"MAIN MENU"* ]]
    [ "$(cat "$WORK/ping.count")" = "5" ]
}

@test "invalid modules appear as warnings and valid counts are correct" {
    add_module M_S_good 0
    mkdir -p "$WORK/app/modules/M_S_bad"
    printf 'Bad\nNo script\n' > "$WORK/app/modules/M_S_bad/info.txt"
    mkdir -p "$WORK/app/modules/random_folder"
    touch "$WORK/app/modules/README"

    run unshare -r bash -c 'printf "0\n" | "$1/main.sh"' _ "$WORK/app"
    [ "$status" -eq 0 ]
    [[ $output == *"Valid modules: 1"* ]]
    [[ $output == *"Invalid modules: 1"* ]]
    [[ $output == *"Invalid module 'M_S_bad'"* ]]
    [[ $output != *"random_folder"* ]]
}

@test "runs correctly when invoked from a different working directory" {
    add_module M_S_one 0
    run unshare -r bash -c 'cd / && printf "1\n0\n" | "$1/main.sh"' _ "$WORK/app"
    [ "$status" -eq 0 ]
    [[ $output == *"MAIN MENU"* ]]
    [ "$(cat "$MARKER")" = "M_S_one" ]
    ls "$WORK/app/logs"/RabbitBoot_*.log >/dev/null
}

@test "SIGTERM during main menu cleans up, logs and exits with 143" {
    add_module M_S_one 0
    mkfifo "$WORK/in"
    ( exec 3>"$WORK/in"; sleep 20 ) &
    local writer=$!
    unshare -r "$WORK/app/main.sh" < "$WORK/in" > "$WORK/out.txt" 2>&1 &
    local app_pid=$!

    # Wait until the app reaches the menu prompt.
    local i
    for i in $(seq 1 50); do
        grep -q "Select an option" "$WORK/out.txt" 2>/dev/null && break
        sleep 0.1
    done
    grep -q "MAIN MENU" "$WORK/out.txt"

    kill -TERM "$app_pid"
    local rc=0
    wait "$app_pid" || rc=$?
    kill "$writer" 2>/dev/null || true
    wait "$writer" 2>/dev/null || true

    [ "$rc" -eq 143 ]
    local log
    log=$(ls "$WORK/app/logs"/RabbitBoot_*.log | head -n 1)
    grep -q "Received SIGTERM" "$log"
    grep -q "RabbitBoot shutdown complete" "$log"
}

@test "SIGINT during main menu exits with 130 and logs interruption" {
    add_module M_S_one 0
    mkfifo "$WORK/in2"
    ( exec 3>"$WORK/in2"; sleep 20 ) &
    local writer=$!
    (
        local i
        for i in $(seq 1 80); do
            grep -q "Select an option" "$WORK/out2.txt" 2>/dev/null && break
            sleep 0.1
        done
        kill -INT "$(cat "$WORK/app.pid" 2>/dev/null)" 2>/dev/null || true
    ) &
    local watcher=$!

    local rc=0
    # Run RabbitBoot in the foreground (not asynchronously) so SIGINT is handled
    # by its trap exactly as in an interactive terminal session.
    unshare -r sh -c 'echo $$ > "$1"; exec "$2/main.sh"' _ "$WORK/app.pid" "$WORK/app" < "$WORK/in2" > "$WORK/out2.txt" 2>&1 || rc=$?

    kill "$writer" 2>/dev/null || true
    wait "$writer" 2>/dev/null || true
    wait "$watcher" 2>/dev/null || true

    [ "$rc" -eq 130 ]
    local log
    log=$(ls "$WORK/app/logs"/RabbitBoot_*.log | head -n 1)
    grep -q "Received SIGINT" "$log"
    grep -q "RabbitBoot shutdown complete" "$log"
}

@test "EOF on input terminates cleanly and logs shutdown" {
    add_module M_S_one 0
    run unshare -r bash -c 'printf "" | "$1/main.sh"' _ "$WORK/app"
    [ "$status" -eq 0 ]
    local log
    log=$(ls "$WORK/app/logs"/RabbitBoot_*.log | head -n 1)
    grep -q "shutdown complete" "$log"
}
