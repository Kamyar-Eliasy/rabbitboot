#!/usr/bin/env bats
# Unit tests: system information detection.

load ../test_helper

setup() {
    setup_rabbitboot_env
    FAKE_BIN="$TEST_ROOT/fakebin"
    mkdir -p "$FAKE_BIN"
    OS_FILE="$TEST_ROOT/os-release"
    CPU_FILE="$TEST_ROOT/cpuinfo"
    MEM_FILE="$TEST_ROOT/meminfo"
    export RABBITBOOT_OS_RELEASE="$OS_FILE"
    export RABBITBOOT_CPUINFO="$CPU_FILE"
    export RABBITBOOT_MEMINFO="$MEM_FILE"

    cat > "$OS_FILE" <<'EOF'
NAME="Ubuntu"
VERSION="24.04 LTS (Noble Numbat)"
ID=ubuntu
ID_LIKE=debian
VERSION_ID="24.04"
PRETTY_NAME="Ubuntu 24.04 LTS"
EOF
    cat > "$CPU_FILE" <<'EOF'
processor	: 0
model name	: Fake Test CPU @ 3.00GHz
processor	: 1
model name	: Fake Test CPU @ 3.00GHz
EOF
    cat > "$MEM_FILE" <<'EOF'
MemTotal:       16384000 kB
MemFree:         1000000 kB
MemAvailable:    8388608 kB
EOF
}

teardown() {
    teardown_rabbitboot_env
}

@test "detects distribution name and version from os-release" {
    system_info_collect
    [ "$SYS_OS_NAME" = "Ubuntu" ]
    [ "$SYS_OS_VERSION" = "24.04" ]
}

@test "detects CPU model and core count from cpuinfo" {
    system_info_collect
    [ "$SYS_CPU_MODEL" = "Fake Test CPU @ 3.00GHz" ]
    [ "$SYS_CPU_CORES" = "2" ]
}

@test "reports RAM in human readable units" {
    system_info_collect
    [ "$SYS_RAM_TOTAL" = "15.6 GiB" ]
    [ "$SYS_RAM_AVAILABLE" = "8.0 GiB" ]
}

@test "converts KiB to human readable units" {
    [ "$(_si_kb_to_human 1024)" = "1.0 MiB" ]
    [ "$(_si_kb_to_human 1572864)" = "1.5 GiB" ]
}

@test "prefers distribution package manager over merely available commands" {
    make_fake_cmd apt-get 0
    make_fake_cmd dnf 0
    PATH="$FAKE_BIN:$PATH" system_info_collect
    [ "$SYS_PACKAGE_MANAGER" = "APT" ]

    cat > "$OS_FILE" <<'EOF'
NAME="Fedora Linux"
ID=fedora
VERSION_ID=40
EOF
    SYS_COLLECTED=0
    PATH="$FAKE_BIN:$PATH" system_info_collect
    [ "$SYS_PACKAGE_MANAGER" = "DNF" ]
}

@test "detects YUM and Zypper when distribution uses them" {
    cat > "$OS_FILE" <<'EOF'
NAME="Rocky Linux"
ID="rocky"
ID_LIKE="rhel centos fedora"
VERSION_ID="9.4"
EOF
    make_fake_cmd yum 0
    PATH="$FAKE_BIN:/usr/bin:/bin" system_info_collect
    [ "$SYS_PACKAGE_MANAGER" = "YUM" ]

    cat > "$OS_FILE" <<'EOF'
NAME="openSUSE Leap"
ID="opensuse-leap"
ID_LIKE="suse opensuse"
VERSION_ID="15.6"
EOF
    make_fake_cmd zypper 0
    SYS_COLLECTED=0
    PATH="$FAKE_BIN:/usr/bin:/bin" system_info_collect
    [ "$SYS_PACKAGE_MANAGER" = "Zypper" ]
}

@test "detects Pacman on Arch-based distributions" {
    cat > "$OS_FILE" <<'EOF'
NAME="Arch Linux"
ID=arch
ID_LIKE="arch"
VERSION_ID="rolling"
EOF
    make_fake_cmd pacman 0
    PATH="$FAKE_BIN:/usr/bin:/bin" system_info_collect
    [ "$SYS_PACKAGE_MANAGER" = "Pacman" ]

    cat > "$OS_FILE" <<'EOF'
NAME="Manjaro Linux"
ID=manjaro
ID_LIKE="arch"
VERSION_ID="rolling"
EOF
    SYS_COLLECTED=0
    PATH="$FAKE_BIN:/usr/bin:/bin" system_info_collect
    [ "$SYS_PACKAGE_MANAGER" = "Pacman" ]
}

@test "missing system utilities do not crash and yield Unknown/fallback values" {
    # Empty PATH means uname, nproc, df, awk are unavailable.
    PATH="$FAKE_BIN" system_info_collect
    [ "$SYS_KERNEL" = "Unknown" ]
    [ "$SYS_ARCH" = "Unknown" ]
    [ "$SYS_CPU_CORES" = "Unknown" ]
    [ "$SYS_PACKAGE_MANAGER" = "Unknown" ]
    [ "$SYS_DISK_TOTAL" = "Unknown" ]
    [ "$SYS_OS_NAME" = "Ubuntu" ]
}

@test "missing os-release yields Unknown" {
    export RABBITBOOT_OS_RELEASE="$TEST_ROOT/does-not-exist"
    PATH="$FAKE_BIN:$PATH" system_info_collect
    [ "$SYS_OS_NAME" = "Unknown" ]
    [ "$SYS_OS_VERSION" = "Unknown" ]
    case $SYS_PACKAGE_MANAGER in APT|DNF|YUM|Pacman|Zypper|Unknown) true ;; *) false ;; esac
}

@test "system_info_display prints all required labels" {
    run bash -c '
        source "'"$PROJECT_ROOT"'/tests/test_helper.bash"
        setup_rabbitboot_env
        export RABBITBOOT_OS_RELEASE="'"$OS_FILE"'"
        export RABBITBOOT_CPUINFO="'"$CPU_FILE"'"
        export RABBITBOOT_MEMINFO="'"$MEM_FILE"'"
        PATH="'"$FAKE_BIN"':$PATH" system_info_collect
        system_info_display
        teardown_rabbitboot_env
    '
    [ "$status" -eq 0 ]
    [[ $output == *"OS:"* ]]
    [[ $output == *"Kernel:"* ]]
    [[ $output == *"CPU:"* ]]
    [[ $output == *"RAM:"* ]]
    [[ $output == *"Disk:"* ]]
    [[ $output == *"Architecture:"* ]]
    [[ $output == *"Package Manager:"* ]]
}

@test "system_info_collect runs only once per session" {
    system_info_collect
    SYS_OS_NAME="Changed"
    system_info_collect
    [ "$SYS_OS_NAME" = "Changed" ]
}

@test "known distribution with missing native package manager reports Unknown" {
    make_fake_cmd apt-get 0
    cat > "$OS_FILE" <<'PPP'
NAME="Fedora Linux"
ID=fedora
VERSION_ID=40
PPP
    PATH="$FAKE_BIN:/usr/bin:/bin" system_info_collect
    [ "$SYS_PACKAGE_MANAGER" = "Unknown" ]

    cat > "$OS_FILE" <<'PPP'
NAME="Debian GNU/Linux"
ID=debian
VERSION_ID="12"
PPP
    rm -f "$FAKE_BIN/apt-get"
    make_fake_cmd dnf 0
    SYS_COLLECTED=0
    PATH="$FAKE_BIN" system_info_collect
    [ "$SYS_PACKAGE_MANAGER" = "Unknown" ]

    make_fake_cmd pacman 0
    cat > "$OS_FILE" <<'PPP'
NAME="Arch Linux"
ID=arch
VERSION_ID="rolling"
PPP
    SYS_COLLECTED=0
    PATH="$FAKE_BIN" system_info_collect
    [ "$SYS_PACKAGE_MANAGER" = "Pacman" ]

    rm -f "$FAKE_BIN/pacman"
    make_fake_cmd apt-get 0
    SYS_COLLECTED=0
    PATH="$FAKE_BIN" system_info_collect
    [ "$SYS_PACKAGE_MANAGER" = "Unknown" ]
}
