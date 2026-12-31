#!/usr/bin/env bats
# Integration tests: full RabbitBoot runs against isolated copies of the project.
# Interactive tests run inside a pseudo-terminal (script) so the TUI can be driven
# with real key sequences. The host OS is never modified; modules are fake and
# only append to marker files.

load ../test_helper

setup() {
    WORK=$(mktemp -d "${TMPDIR:-/tmp}/rabbitboot-int.XXXXXX")
    mkdir -p "$WORK/app" "$WORK/fakebin"
    cp -r "$PROJECT_ROOT/core" "$WORK/app/core"
    cp "$PROJECT_ROOT/main.sh" "$WORK/app/main.sh"
    mkdir -p "$WORK/app/modules" "$WORK/app/logs" "$WORK/app/tmp"
    MARKER="$WORK/marker.txt"
    export MARKER

    PTY_SCRIPT_PID=""
    PTY_OUT=""
    PTY_IN=""
    PTY_FD_OPEN=0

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
    if [[ -n ${PTY_SCRIPT_PID:-} ]] && kill -0 "$PTY_SCRIPT_PID" 2>/dev/null; then
        kill -TERM "$PTY_SCRIPT_PID" 2>/dev/null || true
        sleep 0.1
        kill -KILL "$PTY_SCRIPT_PID" 2>/dev/null || true
        wait "$PTY_SCRIPT_PID" 2>/dev/null || true
    fi
    if [[ ${PTY_FD_OPEN:-0} == 1 ]]; then
        exec 9>&-
        PTY_FD_OPEN=0
    fi
    if [[ -n ${WORK:-} && -d ${WORK:-} && $WORK == *"/rabbitboot-int."* ]]; then
        rm -rf -- "$WORK"
    fi
}

add_module() {
    local name=$1 display=$2 code=$3
    local dir="$WORK/app/modules/$name"
    mkdir -p "$dir"
    printf '%s\nDescription of %s\n' "$display" "$display" > "$dir/info.txt"
    cat > "$dir/module.sh" <<EOF
#!/usr/bin/env bash
printf '%s\\n' "$name" >> "$MARKER"
echo "secret-output-of-$name"
exit $code
EOF
    chmod +x "$dir/module.sh"
}

# Command that runs the app as simulated root inside a pty.
tui_cmd() {
    printf 'unshare -r %q' "$WORK/app/main.sh"
}

# Start the app attached to a pseudo-terminal. Output goes to $PTY_OUT and
# input is held open through a FIFO on fd 3 so keys can be sent on demand.
start_pty_app() {
    local cmd=$1
    PTY_OUT="$WORK/out.txt"
    PTY_IN="$WORK/pty.in"
    rm -f "$PTY_OUT" "$PTY_IN"
    : > "$PTY_OUT"
    mkfifo "$PTY_IN"
    # env resets SIGINT to default: background jobs in non-interactive shells
    # otherwise inherit SIG_IGN, which cannot be trapped by the child.
    TERM=xterm NO_COLOR=1 env --default-signal=INT \
        script -q -e -f -E never -c "$cmd" "$PTY_OUT" < "$PTY_IN" > /dev/null 2>&1 &
    PTY_SCRIPT_PID=$!
    exec 9>"$PTY_IN"
    PTY_FD_OPEN=1
}

# Wait until the pty transcript contains the given fixed string.
pty_wait_for() {
    local pattern=$1 i
    for (( i = 0; i < 240; i++ )); do
        if grep -aq -- "$pattern" "$PTY_OUT" 2>/dev/null; then
            return 0
        fi
        if ! kill -0 "$PTY_SCRIPT_PID" 2>/dev/null; then
            grep -aq -- "$pattern" "$PTY_OUT" 2>/dev/null
            return
        fi
        sleep 0.05
    done
    return 1
}

pty_send() {
    printf '%b' "$1" >&9
}

# Wait until the given fixed string occurs more times than the baseline count.
pty_wait_for_new() {
    local pattern=$1 before=$2 i count
    for (( i = 0; i < 240; i++ )); do
        count=$(grep -ao -- "$pattern" "$PTY_OUT" 2>/dev/null | wc -l)
        if (( count > before )); then
            return 0
        fi
        if ! kill -0 "$PTY_SCRIPT_PID" 2>/dev/null; then
            count=$(grep -ao -- "$pattern" "$PTY_OUT" 2>/dev/null | wc -l)
            (( count > before ))
            return
        fi
        sleep 0.05
    done
    return 1
}

# Wait for the execution summary, confirm with Enter, and wait for the reopened menu.
pty_ack_execution() {
    pty_wait_for "Execution Summary"
    pty_wait_for "Return to the main menu?"
    local before_menu
    before_menu=$(grep -ao -- "Selected: 0" "$PTY_OUT" 2>/dev/null | wc -l)
    pty_send '\n'
    pty_wait_for_new "Selected: 0" "$before_menu"
}

# Startup confirmation prompts.
pty_confirm_first() {
    pty_wait_for "Continue to module discovery?"
    pty_send '\n'
}

pty_confirm_second() {
    pty_wait_for "Open the main menu?"
    pty_send '\n'
}

# Confirm both startup prompts and wait until the interactive menu is ready.
pty_enter_menu() {
    pty_confirm_first
    pty_confirm_second
    pty_wait_for "SPACE Select / Deselect"
}

# Wait for the pty app to finish; returns the app exit code (124 on timeout).
pty_finish() {
    local rc=0 i
    for (( i = 0; i < 240; i++ )); do
        if ! kill -0 "$PTY_SCRIPT_PID" 2>/dev/null; then
            break
        fi
        sleep 0.05
    done
    if kill -0 "$PTY_SCRIPT_PID" 2>/dev/null; then
        kill -TERM "$PTY_SCRIPT_PID" 2>/dev/null || true
        sleep 0.1
        kill -KILL "$PTY_SCRIPT_PID" 2>/dev/null || true
        rc=124
    fi
    if (( rc == 0 )); then
        wait "$PTY_SCRIPT_PID" || rc=$?
    else
        wait "$PTY_SCRIPT_PID" 2>/dev/null || true
    fi
    if (( PTY_FD_OPEN )); then
        exec 9>&-
        PTY_FD_OPEN=0
    fi
    rm -f "$PTY_IN"
    return "$rc"
}

@test "refuses to start without root privileges and prints a sudo hint" {
    if [ "$(id -u)" -eq 0 ]; then
        skip "This test verifies non-root behavior"
    fi
    add_module M_S_one "One Install" 0

    run bash -c 'printf "0\n" | "$1/main.sh"' _ "$WORK/app"
    [ "$status" -eq 1 ]
    [[ $output == *"root privileges are required"* ]]
    [[ $output == *"sudo"* ]]
    [[ $output != *"Linux Server Bootstrap"* ]]
    [[ $output != *"Software Installation"* ]]
    # No log or capture directory is created when startup is refused.
    [ -z "$(ls -A "$WORK/app/logs")" ]
    [ -z "$(ls -A "$WORK/app/tmp")" ]
    [ ! -e "$MARKER" ]
}

@test "full startup, selection workflow, sequential run with failure, and exit" {
    add_module M_S_one "One Install" 0
    add_module M_S_two "Two Install" 5
    add_module C_S_three "Three Config" 0

    start_pty_app "$(tui_cmd)"
    pty_enter_menu
    # Select both install modules, confirm to enter config, select it,
    # confirm to enter review, confirm execution, then quit.
    pty_send ' \x1b[B \r\r \r\r\r'
    pty_ack_execution
    pty_send 'q'
    local rc=0
    pty_finish || rc=$?
    [ "$rc" -eq 0 ]

    local output
    output=$(cat "$PTY_OUT")

    # Startup sequence shown once, no repetition after returning to menu.
    [ "$(grep -ac 'SYSTEM INFORMATION' <<< "$output")" -eq 1 ]
    [ "$(grep -ac '^USAGE' <<< "$output")" -eq 1 ]
    [[ $output == *"Package Manager:"* ]]
    [[ $output == *"Valid modules: 2"* ]]
    [[ $output == *"Invalid modules: 0"* ]]
    [[ $output == *"Continue to module discovery?"* ]]
    [[ $output == *"Open the main menu?"* ]]

    # Detailed execution summary is shown before the menu and confirmed with Enter.
    [[ $output == *"Execution Summary"* ]]
    [[ $output == *"Return to the main menu?"* ]]
    [[ $output != *"Completed with 1 failed module(s)."* ]]

    # All three stages were visited.
    [[ $output == *"Software Installation"* ]]
    [[ $output == *"System Configuration"* ]]
    [[ $output == *"Final Confirmation"* ]]
    [[ $output == *"Selected Modules: 3"* ]]

    # Internal module prefixes and raw module output never appear in the UI.
    [[ $output != *"M_S_"* ]]
    [[ $output != *"C_S_"* ]]
    [[ $output != *"secret-output-of-"* ]]

    # Sequential execution with middle failure continues, installs before config.
    [ "$(cat "$MARKER")" = $'M_S_one
M_S_two
C_S_three' ]
    [[ $output == *"[1] One Install"*"Status: Successfully Completed"*"[2] Two Install"*"Status: Failed"*"Reason: Module exited with code 5."*"[3] Three Config"*"Status: Successfully Completed"* ]]
    [[ $output == *"Total Modules: 3"* ]]
    [[ $output == *"Successful:    2"* ]]
    [[ $output == *"Failed:        1"* ]]

    # Log file created with all key events.
    local log
    log=$(ls "$WORK/app/logs"/RabbitBoot_*.log | head -n 1)
    [ -f "$log" ]
    grep -q "RabbitBoot starting" "$log"
    grep -q "Module discovery complete" "$log"
    grep -q "Connectivity check succeeded" "$log"
    grep -q "User selected modules: 1 2 3" "$log"
    grep -q "Module execution started: Two Install" "$log"
    grep -q "exit_code=5" "$log"
    grep -q "RabbitBoot shutdown complete" "$log"
}

@test "successful run shows execution summary, waits for Enter, and reopens menu" {
    add_module M_S_one "One Install" 0

    start_pty_app "$(tui_cmd)"
    pty_enter_menu
    # Select the install module, confirm through config/review, confirm execution.
    pty_send ' \r\r\r\r\r'
    pty_ack_execution
    pty_send 'q'
    local rc=0
    pty_finish || rc=$?
    [ "$rc" -eq 0 ]

    local output
    output=$(cat "$PTY_OUT")
    [[ $output == *"Execution Summary"* ]]
    [[ $output == *"[1] One Install"*"Status: Successfully Completed"* ]]
    [[ $output == *"Total Modules: 1"* ]]
    [[ $output == *"Successful:    1"* ]]
    [[ $output == *"Failed:        0"* ]]
    [[ $output == *"Return to the main menu?"* ]]
    [[ $output != *"All selected modules completed successfully."* ]]
    [ "$(cat "$MARKER")" = "M_S_one" ]
}

@test "Q at execution summary confirmation exits RabbitBoot" {
    add_module M_S_one "One Install" 0

    start_pty_app "$(tui_cmd)"
    pty_enter_menu
    pty_send ' \r\r\r\r\r'
    pty_wait_for "Execution Summary"
    pty_wait_for "Return to the main menu?"
    pty_send 'q\n'
    local rc=0
    pty_finish || rc=$?
    [ "$rc" -eq 0 ]

    [ "$(cat "$MARKER")" = "M_S_one" ]
    local log
    log=$(ls "$WORK/app/logs"/RabbitBoot_*.log | head -n 1)
    grep -q "User chose not to return to the main menu after module execution." "$log"
}

@test "modules execute only after Install and Confirm is activated" {
    add_module M_S_one "One Install" 0
    add_module C_S_three "Three Config" 0

    start_pty_app "$(tui_cmd)"
    pty_enter_menu
    # Select one install module, confirm to config, select one, confirm to review.
    pty_send ' \r\r \r\r'
    pty_wait_for "Selected Modules: 2"
    [ ! -e "$MARKER" ]
    [[ $(cat "$PTY_OUT") == *"Final Confirmation"* ]]

    # Activate the highlighted Install and Confirm action.
    pty_send '\r'
    pty_ack_execution
    [ -e "$MARKER" ]
    [ "$(cat "$MARKER")" = $'M_S_one
C_S_three' ]

    pty_send 'q'
    local rc=0
    pty_finish || rc=$?
    [ "$rc" -eq 0 ]
}

@test "final review cancel clears selections and returns to initial state without executing" {
    add_module M_S_one "One Install" 0
    add_module C_S_three "Three Config" 0

    start_pty_app "$(tui_cmd)"
    pty_enter_menu
    # Select one of each, confirm into review, move to Cancel and activate it.
    pty_send ' \r\r \r\r\x1b[B\x1b[B\x1b[B\r'
    pty_wait_for "Final Confirmation"
    pty_wait_for "Selection cancelled"

    # Cancel never executes a module.
    [ ! -e "$MARKER" ]
    local log
    log=$(ls "$WORK/app/logs"/RabbitBoot_*.log | head -n 1)
    ! grep -q "Module execution started" "$log"

    # A fresh selection session starts cleanly with no old selections.
    pty_send ' \r\r\r\r\r'
    pty_ack_execution
    pty_send 'q'
    local rc=0
    pty_finish || rc=$?
    [ "$rc" -eq 0 ]

    local output
    output=$(cat "$PTY_OUT")
    [[ $output == *"Final Confirmation"* ]]
    [[ $output == *"Selection cancelled"* ]]
    [ "$(cat "$MARKER")" = "M_S_one" ]
}

@test "empty stages can be skipped and empty review prevents execution" {
    add_module M_S_one "One Install" 0
    add_module C_S_three "Three Config" 0

    start_pty_app "$(tui_cmd)"
    pty_enter_menu

    # Continue from Installation with zero selected modules (confirm with second Enter).
    pty_send '\r'
    pty_wait_for "Press ENTER again to continue to System Configuration."
    pty_send '\r'
    pty_wait_for "B     Back"
    # Continue from Configuration with zero selected modules (confirm again).
    pty_send '\r'
    pty_wait_for "Press ENTER again to continue to Final Confirmation."
    pty_send '\r'
    pty_wait_for "Selected Modules: 0"
    pty_wait_for "No modules selected. Select at least one module to execute."
    [ ! -e "$MARKER" ]

    # Activating Install and Confirm with nothing selected must not execute.
    pty_send '\r'
    sleep 0.2
    [ ! -e "$MARKER" ]
    pty_send 'q'
    local rc=0
    pty_finish || rc=$?
    [ "$rc" -eq 0 ]

    local output
    output=$(cat "$PTY_OUT")
    [[ $output == *"Final Confirmation"* ]]
    [[ $output == *"Selected Modules: 0"* ]]
    [[ $output != *"Execution Summary"* ]]
    [[ $output != *"Running module"* ]]
}

@test "installation-only selection executes only installation modules" {
    add_module M_S_alpha "Alpha Install" 0
    add_module M_S_beta "Beta Install" 0
    add_module C_S_gamma "Gamma Config" 0

    start_pty_app "$(tui_cmd)"
    pty_enter_menu
    # Select Alpha only, confirm through both stages, confirm execution, then quit.
    pty_send ' \r\r\r\r\r'
    pty_ack_execution
    pty_send 'q'
    local rc=0
    pty_finish || rc=$?
    [ "$rc" -eq 0 ]

    local output
    output=$(cat "$PTY_OUT")
    [[ $output == *"Final Confirmation"* ]]
    [[ $output == *"Selected Modules: 1"* ]]
    [ "$(cat "$MARKER")" = "M_S_alpha" ]
    [[ $output != *"Running module: Beta Install"* ]]
    [[ $output != *"Running module: Gamma Config"* ]]
}

@test "configuration-only selection executes only configuration modules" {
    add_module M_S_alpha "Alpha Install" 0
    add_module C_S_gamma "Gamma Config" 0

    start_pty_app "$(tui_cmd)"
    pty_enter_menu
    # Skip installation selection, select Gamma, confirm through stages, then quit.
    pty_send '\r\r \r\r\r'
    pty_ack_execution
    pty_send 'q'
    local rc=0
    pty_finish || rc=$?
    [ "$rc" -eq 0 ]

    local output
    output=$(cat "$PTY_OUT")
    [[ $output == *"Final Confirmation"* ]]
    [[ $output == *"Selected Modules: 1"* ]]
    [ "$(cat "$MARKER")" = "C_S_gamma" ]
    [[ $output != *"Running module: Alpha Install"* ]]
}

@test "connectivity failure blocks menu; exit option terminates cleanly" {
    printf '#!/usr/bin/env bash\nexit 1\n' > "$WORK/fakebin/ping"
    chmod +x "$WORK/fakebin/ping"
    add_module M_S_one "One Install" 0

    start_pty_app "$(tui_cmd)"
    pty_confirm_first
    pty_wait_for "Internet connection unavailable."
    pty_send '0\n'
    local rc=0
    pty_finish || rc=$?
    [ "$rc" -eq 0 ]

    local output
    output=$(cat "$PTY_OUT")
    [[ $output == *"Internet connection unavailable."* ]]
    [[ $output != *"SPACE Select / Deselect"* ]]
    [ ! -e "$MARKER" ]
}

@test "connectivity retry then continue to menu" {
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
    add_module M_S_one "One Install" 0

    start_pty_app "$(tui_cmd)"
    pty_confirm_first
    pty_wait_for "Internet connection unavailable."
    pty_send '1\n'
    pty_confirm_second
    pty_wait_for "SPACE Select / Deselect"
    pty_send 'q'
    local rc=0
    pty_finish || rc=$?
    [ "$rc" -eq 0 ]

    local output
    output=$(cat "$PTY_OUT")
    [[ $output == *"Internet connection unavailable."* ]]
    [[ $output == *"Internet connection available."* ]]
    [[ $output == *"Software Installation"* ]]
    [ "$(cat "$WORK/ping.count")" = "5" ]
    [ ! -e "$MARKER" ]
}

@test "invalid modules appear as warnings and valid counts are correct" {
    add_module M_S_good "Good Install" 0
    mkdir -p "$WORK/app/modules/M_S_bad"
    printf 'Bad\nNo script\n' > "$WORK/app/modules/M_S_bad/info.txt"
    mkdir -p "$WORK/app/modules/random_folder"
    touch "$WORK/app/modules/README"

    start_pty_app "$(tui_cmd)"
    pty_enter_menu
    pty_send 'q'
    local rc=0
    pty_finish || rc=$?
    [ "$rc" -eq 0 ]

    local output
    output=$(cat "$PTY_OUT")
    [[ $output == *"Valid modules: 1"* ]]
    [[ $output == *"Invalid modules: 1"* ]]
    [[ $output == *"Invalid module 'M_S_bad'"* ]]
    [[ $output != *"random_folder"* ]]
}

@test "runs correctly when invoked from a different working directory" {
    add_module M_S_one "One Install" 0

    start_pty_app "cd / && $(tui_cmd)"
    pty_enter_menu
    pty_send ' \r\r\r\r\r'
    pty_ack_execution
    pty_send 'q'
    local rc=0
    pty_finish || rc=$?
    [ "$rc" -eq 0 ]

    local output
    output=$(cat "$PTY_OUT")
    [[ $output == *"Final Confirmation"* ]]
    [ "$(cat "$MARKER")" = "M_S_one" ]
    ls "$WORK/app/logs"/RabbitBoot_*.log >/dev/null
}

@test "normal exit restores terminal settings exactly and shows the cursor" {
    add_module M_S_one "One Install" 0
    local wrapper="$WORK/stty-wrapper.sh" state="$WORK/stty-state.txt"
    cat > "$wrapper" <<EOF
#!/usr/bin/env bash
before=\$(stty -g)
"$WORK/app/main.sh"
rc=\$?
after=\$(stty -g)
{
    printf '%s\\n' "\$before"
    printf '%s\\n' "\$after"
    printf '%s\\n' "\$rc"
} > "$state"
exit "\$rc"
EOF
    chmod +x "$wrapper"

    start_pty_app "unshare -r $wrapper"
    pty_enter_menu
    pty_send 'q'
    local rc=0
    pty_finish || rc=$?
    [ "$rc" -eq 0 ]

    local before="" after="" app_rc=""
    {
        IFS= read -r before
        IFS= read -r after
        IFS= read -r app_rc
    } < "$state"
    [ -n "$before" ]
    [ "$before" = "$after" ]
    [ "$app_rc" -eq 0 ]

    local output
    output=$(cat "$PTY_OUT")
    [[ $output == *$'\033[?1049h'* ]]
    [[ $output == *$'\033[?25l'* ]]
    [[ $output == *$'\033[?1049l'* ]]
    [[ $output == *$'\033[?25h'* ]]
}

@test "Ctrl+C during menu exits with 130, logs interruption and restores terminal" {
    add_module M_S_one "One Install" 0
    start_pty_app "unshare -r sh -c 'echo \$\$ > $WORK/app.pid; exec $WORK/app/main.sh'"
    pty_enter_menu

    pty_send '\x03'
    local rc=0
    pty_finish || rc=$?

    [ "$rc" -eq 130 ]
    local log
    log=$(ls "$WORK/app/logs"/RabbitBoot_*.log | head -n 1)
    grep -q "Received SIGINT" "$log"
    grep -q "RabbitBoot shutdown complete" "$log"
    local output
    output=$(cat "$PTY_OUT")
    [[ $output == *$'\033[?1049l'* ]]
    [[ $output == *$'\033[?25h'* ]]
    [ ! -e "$MARKER" ]
}

@test "SIGTERM during menu cleans up, logs and exits with 143" {
    add_module M_S_one "One Install" 0
    start_pty_app "unshare -r sh -c 'echo \$\$ > $WORK/app.pid; exec $WORK/app/main.sh'"
    pty_enter_menu

    kill -TERM "$(cat "$WORK/app.pid")"
    local rc=0
    pty_finish || rc=$?

    [ "$rc" -eq 143 ]
    local log
    log=$(ls "$WORK/app/logs"/RabbitBoot_*.log | head -n 1)
    grep -q "Received SIGTERM" "$log"
    grep -q "RabbitBoot shutdown complete" "$log"
    local output
    output=$(cat "$PTY_OUT")
    [[ $output == *$'\033[?1049l'* ]]
    [[ $output == *$'\033[?25h'* ]]
}

@test "SIGINT during menu exits with 130 and logs interruption" {
    add_module M_S_one "One Install" 0
    start_pty_app "unshare -r sh -c 'echo \$\$ > $WORK/app.pid; exec $WORK/app/main.sh'"
    pty_enter_menu

    kill -INT "$(cat "$WORK/app.pid")"
    local rc=0
    pty_finish || rc=$?

    [ "$rc" -eq 130 ]
    local log
    log=$(ls "$WORK/app/logs"/RabbitBoot_*.log | head -n 1)
    grep -q "Received SIGINT" "$log"
    grep -q "RabbitBoot shutdown complete" "$log"
    local output
    output=$(cat "$PTY_OUT")
    [[ $output == *$'\033[?1049l'* ]]
    [[ $output == *$'\033[?25h'* ]]
}

@test "non-interactive invocation exits gracefully with a clear message" {
    add_module M_S_one "One Install" 0

    run unshare -r bash -c 'printf "" | "$1/main.sh"' _ "$WORK/app"
    [ "$status" -eq 1 ]
    [[ $output == *"interactive terminal is required"* ]]
    [ ! -e "$MARKER" ]
    local log
    log=$(ls "$WORK/app/logs"/RabbitBoot_*.log | head -n 1)
    grep -q "Non-interactive terminal detected" "$log"
    grep -q "RabbitBoot shutdown complete" "$log"
}
