# RabbitBoot Module Format

A module is a directory inside `modules/` that contains exactly the two required files:

```text
modules/
└── M_S_my_module/        # or C_S_my_module
    ├── module.sh         # executable entry point
    └── info.txt          # metadata shown in the menu
```

## Naming Convention

| Prefix | Category | Example |
|--------|----------|---------|
| `M_S_` | Software installation | `M_S_docker`, `M_S_nginx` |
| `C_S_` | System configuration | `C_S_ssh`, `C_S_firewall` |

The module name after the prefix must match `[A-Za-z0-9][A-Za-z0-9_-]*`.

Validation rules applied during discovery:

- Only directories under `modules/` are considered; regular files and unrelated
  directories (for example `docs/` or `.hidden/`) are ignored.
- Directory names that look like modules but have an incorrect prefix (for example
  `M_X_foo`, `C_X_foo`, `X_S_foo`) are reported as **invalid modules**.
- Symbolic links are never followed. A symlinked module directory is invalid.
- `module.sh` must exist, be a regular file (not a symlink) and be executable.
- `info.txt` must exist, be a regular file (not a symlink), be readable, and contain at
  least one non-empty line.

Invalid modules are counted, logged as warnings, and shown to the user; they never crash
RabbitBoot. Discovery and help operations read metadata only and **never execute**
`module.sh`.

## `info.txt` Format

```text
Display Name
Description line 1
Description line 2
Additional description
```

- The first non-empty line (leading/trailing whitespace trimmed) is the display name
  shown in the menu (internal prefixes are never shown).
- All remaining lines form the optional module description.
- Empty or whitespace-only files make the module invalid.
- The file is treated strictly as plain text metadata and is never sourced or executed.

Example:

```text
Docker Engine
Installs Docker Engine and the Compose plugin.
Configures the official Docker repository for this distribution.
```

## `module.sh` Requirements

- Must start with a shebang (for example `#!/usr/bin/env bash`).
- Must be executable (`chmod +x module.sh`).
- Is executed as `./module.sh` with its working directory set to the module directory.
- Should exit `0` on success and non-zero on failure. The exact exit code is displayed
  and logged.
- May report its actual outcome through the file path in `RABBITBOOT_RESULT_FILE`
  (when set by Core). Use simple `key=value` lines:
  - `status=` one of `already_installed`, `installed`, `configured`, `completed`,
    `failed`, `skipped`.
  - `action=` optional short description of the operation performed.
  - `reason=` optional short failure reason.
  - If no valid status is reported, Core falls back to `completed` for exit `0` and
    `failed` for non-zero exits. An exit code of `0` never implies `installed`; modules
    such as package installers must explicitly report `already_installed` vs
    `installed`.
- stdout and stderr are captured separately to protected files (`module_<id>.out` and
  `module_<id>.err`, mode `600` inside a `700` directory) and are **not** shown in the
  interactive menu. Do not print secrets to stdout/stderr; treat the capture files as
  potentially sensitive.
- A failing module (non-zero exit) does not stop other selected modules from running and
  does not terminate RabbitBoot.
- Modules are trusted executable code and are **not sandboxed**. Only install modules you
  trust.
- Modules should be idempotent and avoid destructive actions without confirmation.
- Installation modules should reuse Core package manager support: detect the package
  manager with `core/system_info.sh` and use `core/package_manager.sh` for package
  state queries and installation commands instead of duplicating package manager logic.

Example non-destructive module (placeholder):

```bash
#!/usr/bin/env bash
set -u
printf 'My module ran successfully.\n'
if [[ -n ${RABBITBOOT_RESULT_FILE:-} ]]; then
    {
        printf 'status=completed\n'
        printf 'action=Module task completed.\n'
    } > "$RABBITBOOT_RESULT_FILE"
fi
exit 0
```

Example package-install module result reporting:

```bash
if package_already_installed; then
    printf 'status=already_installed\n' > "$RABBITBOOT_RESULT_FILE"
    printf 'action=No installation required.\n' >> "$RABBITBOOT_RESULT_FILE"
else
    install_package || {
        printf 'status=failed\n' > "$RABBITBOOT_RESULT_FILE"
        printf 'reason=Package installation failed.\n' >> "$RABBITBOOT_RESULT_FILE"
        exit 1
    }
    printf 'status=installed\n' > "$RABBITBOOT_RESULT_FILE"
    printf 'action=Package installation completed.\n' >> "$RABBITBOOT_RESULT_FILE"
fi
```

## Testing a New Module

1. Create the directory and files:

   ```bash
   mkdir -p modules/M_S_my_module
   cat > modules/M_S_my_module/info.txt <<'EOF'
My Module
Short description of what the module does.
EOF
   cat > modules/M_S_my_module/module.sh <<'EOF'
#!/usr/bin/env bash
echo "My Module output"
exit 0
EOF
   chmod +x modules/M_S_my_module/module.sh
   ```

2. Run RabbitBoot (`sudo ./main.sh`), confirm the module appears in the appropriate
   Software Installation or System Configuration stage and that discovery reports it as
   valid.
3. Continue to Final Confirmation and confirm the module is listed; the module is not
   executed before activating `Install and Confirm`.
4. Activate `Install and Confirm` and confirm the result line shows success or failure,
   the exit code and the capture file paths. Then confirm the final `Execution Summary`
   reports the expected status (and action/reason), and test both Enter (return to menu)
   and Q (quit). Inspect the capture files if you need to debug module output.

## Notes and Limitations

- Modules are not sandboxed and run with the privileges of the user running RabbitBoot.
- Signals received while a module is running are handled after the module returns.
- Captured output files remain under `tmp/module-run.*/` after exit as debugging
  references. RabbitBoot keeps the newest `RABBITBOOT_KEEP_RUNS` (default 10) capture
  directories and prunes older ones when a new module run directory is created.
