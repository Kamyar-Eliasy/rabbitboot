# RabbitBoot

RabbitBoot is a modular Linux server bootstrap and management framework written in Bash.
This initial version provides the interactive terminal menu and the minimal Core
infrastructure required to discover, describe and execute modules safely.

> **Scope of this version:** the menu system, Core infrastructure, and installation-only
> software modules (`M_S_ssh`, `M_S_docker`, `M_S_python`, `M_S_monitoring_tools`,
> `M_S_network_tools`, `M_S_fail2ban`, `M_S_firewall`, `M_S_nginx`, `M_S_kubernetes`)
> are implemented. Configuration modules are not implemented yet; `M_S_example` and
> `C_S_example` remain non-destructive placeholders.

## Features

- Minimal multi-step interactive terminal menu generated dynamically from discovered
  modules (Archinstall-inspired): Software Installation → System Configuration → Final
  Confirmation → Execution.
- Two module categories:
  - `M_S_*` — software installation modules
  - `C_S_*` — system configuration modules
- Display names come from module `info.txt`; internal `M_S_`/`C_S_` identifiers are never
  shown in the menu.
- Keyboard navigation with arrow keys, Space to toggle, Enter to continue/activate,
  B to go back and Q to quit; selections persist between stages. Pressing Enter once
  in a selection stage asks for confirmation and a second Enter moves to the next stage.
- Final review lists only selected modules, separates install/config selections, and
  executes only after explicit **Install and Confirm** activation.
- Startup sequence: banner, system information, user confirmation, module discovery,
  connectivity check (5-second timeout), user confirmation, usage instructions and main
  menu (never repeated after module execution).
- After module execution, a detailed `Execution Summary` in execution order reports
  each module's actual outcome (`Already Installed`, `Successfully Installed`,
  `Successfully Configured`, `Successfully Completed`, `Failed`, or `Skipped`), optional
  action/failure reason, and successful/failed/skipped counts. Modules report outcomes
  through `RABBITBOOT_RESULT_FILE`; missing/invalid results fall back to exit-code
  status. Enter reopens the menu and Q exits.
- System information: distribution, version, kernel, CPU model, CPU cores, total/available
  RAM, total/available disk, architecture and detected package manager
  (APT, DNF, YUM, Pacman, Zypper). If the distribution family is known but its native package
  manager is missing, `Unknown` is shown (no unrelated manager is substituted). Missing
  utilities yield `Unknown` instead of crashing.
- Module discovery validates naming, required files (`module.sh`, `info.txt`),
  executability and non-empty metadata. Modules are never executed during discovery or help.
- Input handling without `eval`; the legacy numeric selection parser remains available
  and is strictly validated (rejects empty input, invalid characters, spaces, unknown IDs,
  duplicates, bad separators and excessively long input; IDs are length/lexicographically
  checked before any Bash arithmetic conversion so very long numeric IDs cannot overflow).
- Sequential module execution: selected installation modules run before configuration
  modules; a failing module never stops the remaining selected modules and never crashes
  the application.
- Module stdout and stderr are captured separately into protected files (directory `0700`,
  files `0600`) and never displayed raw in the interactive menu.
- When a new module run starts, old capture directories are pruned automatically: the
  newest `RABBITBOOT_KEEP_RUNS` (default `10`) `tmp/module-run.*` directories are kept.
- Per-session logging with levels `INFO`, `SUCCESS`, `WARNING`, `ERROR`, `DEBUG`.
- Loading indicators on stderr (disabled automatically when stderr is not a terminal).
- Cleanup on `SIGINT` (exit 130) and `SIGTERM` (exit 143).

## Screenshots

Actual captures from an interactive RabbitBoot session using the example modules.

**Software Installation** — module selected, with the first Enter asking for confirmation:

![Software Installation stage with confirmation prompt](docs/screenshots/01-software-installation.png)

**System Configuration** — configuration stage confirmation prompt:

![System Configuration stage with confirmation prompt](docs/screenshots/02-system-configuration.png)

**Final Confirmation** — selected modules and available actions:

![Final Confirmation review screen](docs/screenshots/03-final-confirmation.png)

## Requirements

- **Root privileges (`sudo`)**: RabbitBoot refuses to start as a non-root user.
- Bash 4.4 or newer (uses associative arrays and `${var,,}`).
- Linux with standard utilities (`uname`, `awk`, `grep`, `df`, `stat`, `mktemp`,
  `readlink`). Connectivity uses `ping` and falls back to `curl` or `wget`; missing
  optional utilities degrade gracefully.
- No Python, Node.js, Docker or other runtimes required.
- Optional for development: [ShellCheck](https://www.shellcheck.net/) and
  [Bats](https://github.com/bats-core/bats-core).

## Installation

```bash
cd /path/to/rabbitboot
chmod +x main.sh modules/*/module.sh tests/run_tests.sh
```

RabbitBoot requires root privileges and must be started with `sudo`; otherwise it prints
a one-line error and exits without creating logs or temporary files. See **Security notes**.

## Usage

```bash
sudo ./main.sh
# or from any directory:
sudo /path/to/rabbitboot/main.sh
```

RabbitBoot requires an interactive terminal (stdin/stdout TTY); if it is not interactive
it exits gracefully with a clear message. The menu has three stages:

1. **Software Installation** — only `M_S_*` modules (installation modules).
2. **System Configuration** — only `C_S_*` modules (configuration modules).
3. **Final Confirmation** — review of selected modules and explicit actions:
   `Install and Confirm`, `Back to Configuration`, `Back to Installation`, `Cancel`.

| Key       | Action                                      |
|-----------|---------------------------------------------|
| Up / Down | Move cursor                                 |
| Space     | Toggle selection of highlighted module      |
| Enter     | Continue / activate highlighted action      |
| B / b     | Go back to the previous selection stage     |
| Q / q     | Quit                                        |

Selection stages can be skipped even when no modules are selected. Pressing Enter once
asks for confirmation and a second Enter moves to the next selection stage (the final
confirmation screen uses its own actions directly). Selections from both stages are
preserved when moving back and forth. Nothing runs until
`Install and Confirm` is activated; with zero selected modules the final review shows a
message and cannot execute. `Cancel` clears all selections and returns to the initial
Software Installation stage without executing modules.
During startup, RabbitBoot asks for confirmation after displaying system information and
again after the connectivity check before opening the menu. Press Enter to continue or Q
to quit.

If the internet connectivity check fails, RabbitBoot shows:

```text
[1] Retry
[0] Exit
```

The main menu is not shown until connectivity is confirmed or the user exits.

## Project Structure

```text
rabbitboot/
├── main.sh
├── core/
│   ├── menu.sh
│   ├── logger.sh
│   ├── system_info.sh
│   ├── package_manager.sh
│   ├── module_discovery.sh
│   ├── module_executor.sh
│   ├── connectivity.sh
│   ├── ui.sh
│   ├── validator.sh
│   └── cleanup.sh
├── modules/
│   ├── M_S_example/
│   │   ├── module.sh
│   │   └── info.txt
│   └── C_S_example/
│       ├── module.sh
│       └── info.txt
├── tests/
│   ├── test_helper.bash
│   ├── unit/
│   ├── integration/
│   └── run_tests.sh
├── docs/
│   ├── architecture.md
│   ├── module-format.md
│   └── screenshots/
├── .gitignore
├── LICENSE
└── README.md
```

See `docs/architecture.md` for Core responsibilities and `docs/module-format.md` for
module development instructions.

## Module Naming Conventions

- `M_S_module_name` — software installation module.
- `C_S_module_name` — system configuration module.
- The name after the prefix must match `[A-Za-z0-9][A-Za-z0-9_-]*`.
- Directories that look like modules but use an incorrect prefix (for example `M_X_foo`
  or `X_S_foo`) are reported as invalid modules. Unrelated directories are ignored.
- Symbolic links are never followed; symlinked module directories are rejected as invalid.

## Module File Requirements

Every valid module directory must contain exactly these required files:

1. `module.sh` — regular file, executable. Executed from its own directory.
2. `info.txt` — regular, readable, non-empty file. First non-empty line is the display
   name; remaining lines are the description.

```text
Display Name
Description line 1
Description line 2
```

## Security Notes

- **Logs:** a new append-only log file is created per startup without clobbering
  (`noclobber` + safe umask); every write re-checks the file and symlinks are refused.
  RabbitBoot only starts as root, so `logs/` is root-owned (tightened to `755` if
  needed) and log files are root-owned `644`. If invoked without root it exits
  immediately with a `sudo` hint and logs nothing.
- **No secrets in logs:** logs contain lifecycle events, system information, paths and
  validated numeric selections only; passwords, tokens, private keys and captured module
  output are never logged.
- **Captured output:** module stdout/stderr are saved separately in
  `tmp/module-run.XXXXXX/` (dir `0700`, files `0600`), never shown raw and not sanitized;
  treat them as potentially sensitive. Old capture dirs are pruned per
  `RABBITBOOT_KEEP_RUNS` (default 10).
- **No `eval`:** input is parsed with regex and arrays only; directory names are never
  executed as shell input.
- **Trusted code:** modules run as trusted executable code and are not sandboxed.
- **Connectivity:** pings multiple targets (`CONNECTIVITY_HOSTS`) and falls back to
  HTTP(S) via `curl`/`wget` (`CONNECTIVITY_HTTP_URLS`) when `ping` is missing or all
  pings fail.

## Testing

Tests are written with Bats and run entirely against temporary directories and fake
modules; they do not modify the host operating system.

```bash
./tests/run_tests.sh
```

Integration tests use `unshare -r` (util-linux) to simulate root in an isolated user
namespace. The runner:
1. Runs ShellCheck on all scripts when `shellcheck` is installed (otherwise prints a note).
2. Locates `bats` on `PATH` (or via the `BATS` environment variable). If Bats is missing it
   prints installation instructions and exits non-zero instead of silently skipping tests.
3. Runs `tests/unit` and `tests/integration`.

If Bats is not installed system-wide, you can use a local copy without root:

```bash
git clone https://github.com/bats-core/bats-core.git /tmp/bats-core
BATS=/tmp/bats-core/bin/bats ./tests/run_tests.sh
```

Test coverage includes: root/sudo enforcement (non-root startup is refused), system info
detection and missing utilities, package manager detection (including no cross-family
fallback), shared package manager helpers and state queries, module discovery (valid/invalid/prefix/
missing files/non-executable/empty metadata/symlinks), multi-step menu rendering and
stage separation (internal prefixes hidden), keyboard selection persistence, review
content/counts, cancel and confirmation flow, interactive vs non-interactive terminal
handling (including EOF/signals), install-before-config sequential execution,
selection-parser validation (including very long numeric IDs), multi-target connectivity,
HTTP fallback, failure and retry, module execution success/failure, separate
stdout/stderr capture, capture retention/pruning, returning to the menu after failure,
logging, log permissions and the unit-level non-root logger warning, temporary file
cleanup, and `SIGINT`/`SIGTERM` handling.

## Current Limitations

- The interactive menu requires a real terminal (TTY) on stdin and stdout; it cannot be
  driven by piped input.
- Real configuration modules are not implemented yet; `C_S_example` is a non-destructive
  placeholder. Software installation modules are installation-only and do not configure
  services, configuration files, firewalls, clusters, or repositories.
- Installation modules run the distribution's normal package-manager transactions on
  APT, DNF, YUM, Pacman and Zypper. Services may be enabled or started by package
  maintainer scripts, just as with a regular non-interactive package install; RabbitBoot
  does not suppress, mask, or directly manage services.
- `SIGINT`/`SIGTERM` are handled between operations; a signal received while a module is
  running is handled after the module process returns (the module itself is not killed
  automatically by RabbitBoot).
- The connectivity check still depends on the probe targets: networks that block ICMP
  and also block or intercept the HTTPS probe URLs (captive portals, strict firewalls,
  proxies requiring authentication) may be reported as unavailable.
- The capture retention policy is count-based (`RABBITBOOT_KEEP_RUNS`, default 10); there
  is no age-based or size-based cleanup yet.
- Captured stdout and stderr are stored in separate files (`.out` and `.err`); they are
  not sanitized and are not merged.
- Module execution is not sandboxed.
- Log rotation is not implemented.

## Roadmap

- Implement remaining software installation modules (for example `M_S_postgresql`,
  `M_S_git`) and real system configuration modules.
- Implement real system configuration modules (for example `C_S_ssh`, `C_S_firewall`,
  `C_S_hostname`).
- Load connectivity targets and other options from a config file under `config/`.
- Add age-based or size-based capture retention in addition to the count-based limit.
- Add log rotation and configurable log retention.
- Extend automated tests for root-only logging behavior in the real root environment.

## Contributing

Contributions are welcome:

1. Fork the repository and create a feature branch.
2. Keep the architecture simple and modular: one clear responsibility per Core file and
   no unnecessary dependencies or abstractions.
3. Follow safe Bash practices (quoted variables, explicit exit-code checks, no `eval`,
   no global `set -e`) and keep scripts ShellCheck-clean.
4. Add or update Bats tests under `tests/` for any change in behavior.
5. Run `./tests/run_tests.sh` (ShellCheck + all tests) before opening a pull request.
6. Describe what changed, why, and how it was tested in the pull request.

Remember that modules are executed as trusted code without sandboxing; never commit
credentials, private keys, logs, captured output or other sensitive data.

## License

RabbitBoot is released under the MIT License. See [LICENSE](LICENSE) for the full text.
