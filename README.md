# RabbitBoot

**RabbitBoot** is a lightweight, modular Linux server bootstrap tool written in Bash. It provides an interactive terminal workflow for selecting and running focused modules that install foundational software on a Linux host.

RabbitBoot is intentionally limited in scope: it prepares the host; it is not intended to become an all-in-one infrastructure management platform.

## Philosophy and Scope

RabbitBoot focuses on a small set of initial host-preparation tasks:

- Discover available modules dynamically.
- Present software-installation and system-configuration stages in an interactive terminal menu.
- Let the operator review the selected modules before execution.
- Reuse shared Core services, including package-manager detection and installation helpers.
- Execute selected modules sequentially and report their outcomes.

The intended host model is to keep the base Linux host relatively small and stable, while placing application workloads and specialized infrastructure services in containers or virtual machines where appropriate.

RabbitBoot and Ansible address different parts of the workflow. RabbitBoot is an interactive bootstrap tool for initial host preparation; Ansible is suited to broader, repeatable configuration and automation. RabbitBoot does not aim to replace Ansible.

The project keeps its Core small and separates module responsibilities. Specialized areas such as comprehensive security hardening, monitoring platforms, backup and restore, and centralized log management are outside the current scope. They can remain independent projects and integrate with RabbitBoot where useful.

## Features

- **Interactive multi-stage menu:** Software Installation → System Configuration → Final Confirmation.
- **Dynamic module discovery:** modules are discovered from the `modules/` directory; their names are not hardcoded into the menu.
- **Metadata-based display:** the menu uses the display name in `info.txt`, not the internal directory prefix.
- **Keyboard navigation:** arrow keys, Space, Enter, B and Q.
- **Explicit execution confirmation:** selected modules are not executed until `Install and Confirm` is activated.
- **Selection persistence:** selections remain intact when navigating back between stages.
- **Sequential execution:** selected installation modules run before selected configuration modules.
- **Shared package-manager layer:** supported package-manager operations are implemented in Core rather than duplicated in modules.
- **Execution reporting:** per-module status, exit code, optional action or failure reason, and a final summary.
- **Protected output capture:** module stdout and stderr are captured separately in files with restrictive permissions.
- **Per-session logging:** lifecycle and diagnostic events are written to a session log.
- **Terminal cleanup:** terminal settings and cursor visibility are restored on normal exit and handled termination signals.

## Current Module Set

The current archive contains nine software-installation modules and one non-destructive configuration example.

| Module | Display name | Responsibility |
|---|---|---|
| `M_S_ssh` | OpenSSH Server | Installs the OpenSSH Server package. |
| `M_S_docker` | Docker Engine | Installs Docker Engine and the modern Docker Compose plugin. |
| `M_S_python` | Python 3 | Installs Python 3, pip and virtual-environment support. |
| `M_S_monitoring_tools` | Monitoring Tools | Installs lightweight resource and process inspection utilities. |
| `M_S_network_tools` | Network Tools | Installs command-line network troubleshooting utilities. |
| `M_S_fail2ban` | Fail2ban | Installs the Fail2ban package. |
| `M_S_firewall` | Firewall | Installs the distribution-appropriate UFW or firewalld package. |
| `M_S_nginx` | Nginx | Installs the Nginx package. |
| `M_S_kubernetes` | Kubernetes Tools | Installs kubectl, kubeadm and kubelet from configured repositories. |

The current `C_S_example` module is a placeholder. **There are no implemented real system-configuration modules in this version.**

### Installation-only behavior

The `M_S_*` modules install packages and perform their documented post-install checks. They do not implement full service or system configuration.

In particular, the current modules do not configure SSH, Nginx, firewall rules, Docker, or a Kubernetes cluster. They do not initialize or join a Kubernetes cluster, install a CNI, or manage kubelet. The firewall module installs the appropriate package but does not enable the firewall or create rules.

RabbitBoot allows the normal behavior of the distribution's package manager and package-maintainer scripts. As a result, a package installation may enable or start a service through the distribution's normal maintainer-script behavior. RabbitBoot does not suppress that behavior and does not directly manage services.

## Supported Package Managers

The shared package-manager layer supports:

| Package manager | Distribution families / examples |
|---|---|
| APT | Debian, Ubuntu and derivatives |
| DNF | Fedora, RHEL, Rocky Linux and AlmaLinux families |
| YUM | YUM-based systems |
| Pacman | Arch Linux and supported Arch derivatives |
| Zypper | openSUSE Leap, openSUSE Tumbleweed and SUSE-family systems |

Detection is performed by Core using distribution information and available native package-manager commands. When the distribution family is recognized but its expected package manager is unavailable, RabbitBoot reports the package manager as `Unknown` rather than silently substituting an unrelated manager. Command-based fallback is used only when the distribution family cannot be identified.

Package names can differ between distributions. Modules use distribution-aware package mappings through the shared Core package-manager interface.

### Package operation behavior

- Package installation is non-interactive.
- Already-installed packages are checked before installation; modules avoid reinstalling packages that are already present.
- Package availability checks are advisory. An unavailable or indeterminate metadata query is distinguished from a confirmed installed state; the real installation transaction is still performed through the detected package manager when appropriate.
- RabbitBoot does not automatically switch to a package manager from another distribution family.
- RabbitBoot does not automatically upgrade installed packages, refresh repositories as a separate operation, add repositories, or import repository signing keys.
- Package-manager output is captured as module output, and the package manager's exit status is propagated.

## Requirements

- Linux.
- Bash 4.4 or newer.
- Root privileges. RabbitBoot refuses to start unless its effective user ID is root.
- An interactive terminal on stdin and stdout.
- Standard system utilities used by the Core, such as `uname`, `awk`, `grep`, `df`, `stat`, `mktemp` and `readlink`.
- A supported package manager for package-installation modules.
- Network connectivity for the startup connectivity check and for package downloads.

Optional development tools:

- [Bats](https://github.com/bats-core/bats-core) for automated tests.
- [ShellCheck](https://www.shellcheck.net/) for static shell analysis.
- `unshare` from util-linux for the integration-test environment.

RabbitBoot itself does not require Python, Node.js, Docker or another application runtime.

## Installation

Clone the repository:

```bash
git clone https://github.com/Kamyar-Eliasy/rabbitboot.git
cd rabbitboot
```

Ensure the entry point, module scripts and test runner are executable:

```bash
chmod +x main.sh modules/*/module.sh tests/run_tests.sh
```

## Usage

Run RabbitBoot with root privileges:

```bash
sudo ./main.sh
```

The script resolves its project directory, so it can also be invoked by absolute path from another working directory:

```bash
sudo /path/to/rabbitboot/main.sh
```

RabbitBoot requires an interactive terminal. It exits with a clear message when stdin or stdout is not a TTY.

### Startup workflow

1. RabbitBoot displays its banner and session-log information.
2. It collects and displays host information, including distribution, version, kernel, CPU, memory, disk, architecture and detected package manager.
3. The operator confirms whether to continue.
4. RabbitBoot discovers and validates modules, then reports valid and invalid module counts.
5. RabbitBoot checks internet connectivity. If the check fails, the operator can retry or exit.
6. After connectivity is confirmed, the operator confirms opening the main menu.

The connectivity check tries multiple ping targets. If `ping` is unavailable or all ping attempts fail, it falls back to HTTP(S) checks using `curl` or `wget` when available.

### Main menu workflow

1. **Software Installation** — displays only `M_S_*` modules.
2. **System Configuration** — displays only `C_S_*` modules.
3. **Final Confirmation** — displays the selected modules in separate installation and configuration sections, along with the total count.
4. **Execution** — begins only after the operator selects `Install and Confirm`.

Each selection stage can be continued even when no module is selected. Enter must be pressed twice to confirm moving from a selection stage to the next stage. Selections are preserved when moving backward.

The Final Confirmation screen provides:

- **Install and Confirm** — execute the selected modules.
- **Back to Configuration** — return to the configuration stage.
- **Back to Installation** — return to the installation stage.
- **Cancel** — clear the current selections and return to the initial selection stage without executing modules.

If no modules are selected, execution is blocked.

### Keyboard controls

| Key | Action |
|---|---|
| `↑` / `↓` | Move the highlighted item |
| `Space` | Select or deselect the highlighted module |
| `Enter` | Continue or activate the highlighted action |
| `B` / `b` | Go back to the previous stage |
| `Q` / `q` | Quit |

After module execution, RabbitBoot displays an execution summary. Press Enter to return to the menu or Q to exit.

## Project Structure

```text
rabbitboot/
├── main.sh
├── core/
│   ├── cleanup.sh
│   ├── connectivity.sh
│   ├── logger.sh
│   ├── menu.sh
│   ├── module_discovery.sh
│   ├── module_executor.sh
│   ├── package_manager.sh
│   ├── system_info.sh
│   ├── ui.sh
│   └── validator.sh
├── modules/
│   ├── C_S_example/
│   │   ├── info.txt
│   │   └── module.sh
│   ├── M_S_docker/
│   ├── M_S_example/
│   ├── M_S_fail2ban/
│   ├── M_S_firewall/
│   ├── M_S_kubernetes/
│   ├── M_S_monitoring_tools/
│   ├── M_S_network_tools/
│   ├── M_S_nginx/
│   ├── M_S_python/
│   └── M_S_ssh/
│       ├── info.txt
│       └── module.sh
├── tests/
│   ├── integration/
│   ├── unit/
│   ├── module_test_helpers.bash
│   ├── run_tests.sh
│   └── test_helper.bash
├── docs/
│   ├── architecture.md
│   ├── module-format.md
│   └── screenshots/
├── .gitignore
└── LICENSE
```

Each module directory contains its own `module.sh` and `info.txt`. The abbreviated module-directory entries above have the same two-file structure as the expanded examples.

### Core responsibilities

| File | Responsibility |
|---|---|
| `main.sh` | Entry point, root check, Core loading, startup workflow and main application loop. |
| `core/menu.sh` | Interactive menu, keyboard handling, selection state and final confirmation. |
| `core/logger.sh` | Session logging and log-file security checks. |
| `core/system_info.sh` | Host information collection and package-manager detection. |
| `core/package_manager.sh` | Shared package-manager commands, package-state queries, availability checks and installation dispatch. |
| `core/module_discovery.sh` | Dynamic module discovery and validation. |
| `core/module_executor.sh` | Sequential execution, protected output capture and execution summary. |
| `core/connectivity.sh` | Multi-target connectivity checks and retry/exit flow. |
| `core/ui.sh` | Terminal messages, formatting and loading indicators. |
| `core/validator.sh` | Input and selection validation. |
| `core/cleanup.sh` | Cleanup and signal handling. |

For further implementation details, see [Architecture](docs/architecture.md) and [Module Format](docs/module-format.md).

## Module Format

A module is a directory under `modules/` whose name begins with one of the supported prefixes:

- `M_S_` — software installation.
- `C_S_` — system configuration.

The name after the prefix must match:

```text
[A-Za-z0-9][A-Za-z0-9_-]*
```

Every valid module directory must contain:

```text
module.sh
info.txt
```

- `module.sh` must be a regular, executable Bash script.
- `info.txt` must be a regular, readable, non-empty file.
- The first non-empty line of `info.txt` is the display name.
- Remaining lines are the optional description.

Discovery reads metadata only. It does not execute modules. Symlinked module directories and symlinked required files are rejected.

### Execution contract

Modules are executed as trusted code from their own module directory, with the privileges of the RabbitBoot process. They are **not sandboxed**.

A module should:

- Return exit code `0` on success and a non-zero code on failure.
- Be idempotent where practical.
- Avoid destructive operations without appropriate safeguards.
- Use the Core package-manager helpers rather than implementing independent package-manager detection or dispatch.
- Avoid printing secrets to stdout or stderr.

Core captures stdout and stderr separately. A module may also report a structured result through the `RABBITBOOT_RESULT_FILE` environment variable. The supported keys are:

```text
status=already_installed|installed|configured|completed|failed|skipped
action=Short description
reason=Short failure reason
```

A non-zero module exit code is treated as a failure even if the result file reports another status. If a valid status is not supplied, Core derives a fallback status from the exit code.

See [Module Format](docs/module-format.md) for the detailed contract and examples.

## Logging and Execution Output

RabbitBoot creates a new log file for each startup under `logs/`. The logger uses restrictive creation settings, avoids clobbering an existing log, rejects symlinked log files and revalidates the log file before writes.

The application runs as root. Under normal operation, the log directory is root-owned with mode `755`, and log files are root-owned with mode `644`. If the logger cannot guarantee its expected security properties, RabbitBoot displays a warning.

Module stdout and stderr are stored separately under:

```text
tmp/module-run.XXXXXX/
```

The capture directory is created with mode `700`, and capture files are created with mode `600`. Raw module output is not printed in the interactive menu. Captured output may contain sensitive information and should be treated accordingly.

The `RABBITBOOT_KEEP_RUNS` environment variable controls how many recent module-run capture directories are retained. Its default value is `10`. Older capture directories are pruned when a new module-run directory is created.

## Security Model and Limitations

- RabbitBoot must already be running as root; it does not elevate privileges or invoke `sudo` itself.
- Modules are trusted executable Bash code and are not sandboxed. Only use modules whose source you trust.
- Discovery and help do not execute module scripts.
- User selections are validated; the Core does not use `eval` to interpret menu input.
- Module output is captured in protected files, but it is not sanitized. Do not write secrets to module output.
- `SIGINT` and `SIGTERM` trigger cleanup and restore terminal state. If a signal arrives while a module is running, RabbitBoot handles it after that module process returns; the running module is not automatically terminated by RabbitBoot.
- The menu requires a real interactive terminal and does not support piped input.
- The connectivity check depends on its configured probe targets. Networks that block ICMP and the HTTP(S) probes may be reported as unavailable.
- Capture retention is count-based. Age-based and size-based retention are not implemented.
- Log rotation is not implemented.
- Real `C_S_*` configuration modules are not yet implemented.

## Testing

The automated tests use Bats and are organized into unit and integration suites.

Run the test suite from the project root:

```bash
./tests/run_tests.sh
```

The runner:

1. Runs ShellCheck when it is installed.
2. Locates Bats on `PATH` or through the `BATS` environment variable.
3. Runs the unit and integration test directories.

If Bats is not installed, the runner exits with an error and prints installation guidance. ShellCheck is optional for the runner; when unavailable, it reports that it was skipped.

A local Bats checkout can be used without a system-wide installation:

```bash
git clone https://github.com/bats-core/bats-core.git /tmp/bats-core
BATS=/tmp/bats-core/bin/bats ./tests/run_tests.sh
```

The current archive contains **333 Bats test cases** across the unit and integration suites. The tests cover package-manager behavior, module installation logic, system information, discovery, menu workflow, validation, execution, logging, connectivity, cleanup and signal handling.

## Roadmap

Future development can focus on capabilities that remain within RabbitBoot's host-bootstrap scope:

- Implement real system-configuration modules using the `C_S_*` module contract.
- Expand module coverage where it supports the project's host-preparation purpose.
- Improve configuration and execution reporting.
- Continue improving module validation and automated test coverage.
- Maintain compatibility with the supported Linux distribution families.

RabbitBoot will continue to prioritize a lightweight Core, clear module responsibilities and minimal unnecessary dependencies.

## Contributing

Contributions are welcome.

1. Fork the repository and create a feature branch.
2. Keep the architecture small and modular, with one clear responsibility per Core file.
3. Follow safe Bash practices: quote variable expansions, check command exit codes, avoid `eval` and avoid global `set -e`.
4. Add or update Bats tests for behavioral changes.
5. Run the available test suite and ShellCheck before submitting a pull request.
6. Explain what changed, why it changed and how it was tested.

Do not commit credentials, private keys, logs, captured module output or other sensitive data. Remember that modules execute with the privileges of the RabbitBoot process and are not sandboxed.

## License

RabbitBoot is released under the MIT License. See [LICENSE](LICENSE) for the full license text.
