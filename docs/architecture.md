# RabbitBoot Architecture

RabbitBoot is intentionally small: a thin entry point (`main.sh`), a set of focused
Core libraries under `core/`, and self-contained modules under `modules/`.

## Startup Sequence

`main.sh` performs the startup sequence exactly once per session:

0. Refuse to start unless running with root privileges (`EUID == 0`), printing a
   one-line `sudo` hint to stderr and exiting with status 1.
1. Resolve the project root independently of the current working directory.
2. Load all Core libraries.
3. Initialize the logger (new append-only log file per startup).
4. Verify that stdin and stdout are interactive terminals; otherwise exit with a clear
   message.
5. Display the RabbitBoot banner and logging security notice if applicable.
6. Collect and display system information (once per session), then require user
   confirmation (Enter to continue, Q to quit).
7. Discover and validate modules, then display valid/invalid counts per category.
8. Check internet connectivity (5-second timeout per probe); block on retry/exit prompt
   until confirmed, then require user confirmation before continuing.
9. Display usage instructions.
10. Enter the multi-step menu workflow: Software Installation → System Configuration →
    Final Confirmation → Execution. After execution the execution summary is displayed
    on the main screen and the user confirms with Enter before the menu reopens.

Returning from module execution re-enters the menu workflow; the startup sequence is
never repeated. The menu uses a raw (non-canonical, no-echo) terminal mode and the
alternate screen; terminal settings and cursor visibility are restored on every exit
path, including `SIGINT`/`SIGTERM`.

## Core Responsibilities

| File | Responsibility |
|------|----------------|
| `main.sh` | Entry point, root-privilege guard, root resolution, Core loading, startup sequence, main input loop, signal traps. Contains no business logic. |
| `core/ui.sh` | Colors (auto-disabled when stdout is not a color terminal or `NO_COLOR` is set), separators, titles, messages and loading indicators (spinner disabled when not a TTY; background spinner process is always stopped). |
| `core/logger.sh` | Per-session log file creation, level filtering (`INFO`, `SUCCESS`, `WARNING`, `ERROR`, `DEBUG`), ownership/permission validation, symlink and replacement protection, non-root security warning. Log helpers never fail the caller. |
| `core/system_info.sh` | Collects OS name/version (`/etc/os-release`), kernel/architecture (`uname`), CPU model and cores (`/proc/cpuinfo`), memory (`/proc/meminfo`), disk (`df`), and package manager (`APT`, `DNF`, `YUM`, `Pacman`, `Zypper` or `Unknown`). Package manager detection uses the distribution family first; if the family is known but its native manager is missing, the result is `Unknown` (no cross-family substitution). Command existence is only used as a fallback when the family is unknown. Collects once per session and caches results in `SYS_*` variables. Missing utilities yield `Unknown`. |
| `core/package_manager.sh` | Shared package manager helpers for Core and modules: supported package manager check, query/install command mapping, metadata-based installed-state query (`dpkg-query`, `rpm`, `pacman`), configured-repository package availability checks (`apt-cache show`, `dnf --cacheonly info`, `yum -C info`, `pacman -Si`, `zypper --non-interactive --no-refresh info`), and non-interactive installation dispatch with fail-closed temporary service-start suppression (temporary `policy-rc.d` on APT; existing policies are preserved and non-APT installs fail safely with a reported limitation). Keeps package manager logic out of individual modules. |
| `core/module_discovery.sh` | Scans `modules/`, validates naming conventions and required files, reads `info.txt` metadata, rejects invalid modules, never executes `module.sh`, never follows symlinks. Stores valid modules in category arrays with counts. |
| `core/validator.sh` | Parses and validates user selections (`1`, `1.2.3`, `1_help`, `0`) using regex and arrays only. Module IDs are checked by digit length/lexicographic comparison against the module count before any Bash arithmetic conversion, preventing integer overflow on very long numeric input. Produces `SELECTION_MODE`, `SELECTION_IDS`, `SELECTION_HELP_ID` or `SELECTION_ERROR`. |
| `core/menu.sh` | Builds the stable sequential ID map (INSTALL modules first, CONFIGURE modules second) and implements the multi-step terminal menu: Software Installation (`M_S_*`), System Configuration (`C_S_*`), Final Confirmation, keyboard/escape-sequence decoding, double-Enter stage confirmation, selection persistence, terminal enter/restore, and non-interactive refusal. Displays only `info.txt` display names (internal prefixes are never shown) and never executes modules. |
| `core/module_executor.sh` | Executes selected modules sequentially, captures stdout and stderr separately into protected files (`.out` / `.err`, mode `600` inside a `700` directory), collects optional per-module results from `RABBITBOOT_RESULT_FILE` (`module_<id>.result`, mode `600`), reports only module name/status/exit code/capture paths, continues after failures, prints the detailed execution summary in execution order, and aggregates successful/failed/skipped counts. Falls back to exit-code status when a module provides no valid result. Applies a count-based retention policy (`RABBITBOOT_KEEP_RUNS`, default 10) that prunes the oldest `tmp/module-run.*` directories. |
| `core/connectivity.sh` | Connectivity check pings multiple targets (`google.com`, `cloudflare.com`, `1.1.1.1`, `8.8.8.8` by default) with a 5-second timeout; any reply succeeds. If `ping` is missing or all pings fail (ICMP blocked), falls back to HTTP(S) checks via `curl` or `wget` against configured probe URLs. Implements the retry/exit prompt and logs attempts. |
| `core/cleanup.sh` | Idempotent shutdown: restores the terminal if the menu was active, stops spinners, removes ephemeral temp files, logs shutdown, handles `SIGINT`/`SIGTERM`. Retained module capture directories are managed by the executor's count-based retention policy. |

### Data Flow

```text
main.sh
  ├─ logger_init()            -> logs/RabbitBoot_<timestamp>.log
  ├─ system_info_collect()    -> SYS_* globals (cached)
  ├─ module_discover()        -> INSTALL_* / CONFIG_* arrays + counts
  ├─ connectivity_ensure()    -> blocks until reachable or exit
  └─ loop:
       menu_run()             -> builds MENU_* ID map, runs multi-step TUI
         ├─ Software Installation (M_S_* modules)
         ├─ System Configuration (C_S_* modules)
         ├─ Final Confirmation (selected modules only)
         ├─ confirm -> MENU_RESULT_IDS (install IDs first, then config IDs)
         └─ quit    -> cleanup_run()
       execute_module_list()  -> execute_module_by_id() sequentially
         └─ per-module result file + detailed summary
              -> Enter confirmation -> reopen menu (Q exits)
```

## Module Categories

- **Software installation modules:** directory name starts with `M_S_`.
- **System configuration modules:** directory name starts with `C_S_`.

Modules are discovered dynamically; no module names are hardcoded anywhere in Core.

## Module Execution Contract

For each selected module, the executor:

1. Re-validates that the module directory, `module.sh` (regular, executable) and
   `info.txt` (regular, readable) still exist and are not symlinks.
2. Logs execution start.
3. Starts the loading indicator.
4. Runs `./module.sh` with working directory set to the module directory, capturing
   stdout to `tmp/module-run.XXXXXX/module_<id>.out` and stderr separately to
   `tmp/module-run.XXXXXX/module_<id>.err` (directory `0700`, files `0600`).
5. Stops the loading indicator and records the exact exit code.
6. Reads the optional result file (`RABBITBOOT_RESULT_FILE`, defaulting to
   `module_<id>.result`) for `status=`, `action=` and `reason=` values. Valid statuses
   are `already_installed`, `installed`, `configured`, `completed`, `failed` and
   `skipped`; invalid or missing status falls back to `completed` (exit 0) or `failed`
   (non-zero). A non-zero exit always yields `failed`.
7. Displays only the module display name, success/failure, exit code and capture paths.
8. Logs completion, exit code and reported result, then continues with the next selected
   module regardless of failure.
9. After all modules finish, prints the detailed `Execution Summary` in execution order
   with each module's status, optional action/reason, and successful/failed/skipped
   counts. The user must confirm with Enter to return to the menu or Q to exit.

Modules are trusted executable code, not sandboxed code.

## Security Model

- No `eval`; no unsafe command construction from user input or directory names.
- User input is validated before use; invalid input returns to the menu.
- Module metadata (`info.txt`) is read as plain text and never executed.
- Logs: new file per startup, created atomically without clobbering; ownership and mode
  are validated (RabbitBoot only runs as root: `755` dir / `644` file, both root-owned;
  the logger library also has a defensive non-root warning path when sourced directly);
  symlinks are refused and every write re-validates the file.
- Captured output lives in owner-only directories/files (separate `.out` and `.err`) and
  is never printed raw. Older capture directories beyond `RABBITBOOT_KEEP_RUNS` are
  pruned automatically.
- The application does not elevate privileges or invoke `sudo`; it refuses to start
  when not already running as root.

## Error Handling

- No global `set -e`; all risky commands use explicit exit-code checks or fallbacks.
- Missing utilities and files degrade to `Unknown` or clear error messages.
- Failed modules do not stop the application or remaining selections.
- `SIGINT`/`SIGTERM` are trapped, spinners stopped, cleanup run, and the process exits with
  130/143.
