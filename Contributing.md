# Contributing to PowerBash

Thank you for your interest in contributing to PowerBash! We welcome contributions that help improve system administration scripting for both Windows and Linux environments. Please read these guidelines to ensure a smooth contribution process.

## Code of Conduct

Committed to providing a welcoming and inclusive environment for all contributors. Be respectful, professional, and constructive in all interactions.

## Getting Started

1. **Fork the repository** on GitHub
2. **Clone your fork** locally: `git clone https://github.com/yourusername/PowerBash.git`
3. **Create a new branch** for your work: `git checkout -b feature/your-feature-name`
4. **Make your changes** following our coding standards
5. **Run the tests and linters** for the files you changed
6. **Submit a pull request** with a clear description

## Contribution Types

Accepted contributions:

- **Bug Fixes**: Corrections to `script.sh` or `script.ps1`
- **New Features**: New subcommands, flags or menu items (keep both scripts in sync)
- **Documentation**: Improvements to `README.md`, comments or guides
- **Tests**: More cases in `tests/test_script.sh` or `tests/test_script.ps1`
- **Performance Improvements**: Optimizations that keep behavior identical

## General Guidelines

- **Parity**: `script.sh` and `script.ps1` must expose the same commands, menu options, options and output fields. If you add a feature, add it to both scripts or document why it is platform-specific.
- **Backward compatibility**: The interactive menu uses fixed numbers (PDF is option 4, Backup 8, Exit 9) and scripts parse the `--json` fields. Do not rename existing fields without a deprecation note.
- **Safety**: Validate all user input (IP addresses, drive letters, process names, paths). Destructive operations must ask for confirmation unless `--yes` / `-Force` is passed.
- **Error Handling**: Return the documented exit codes (0 success, 1 error, 2 usage error, 3 hash mismatch) and log clear messages.
- **Security**: Never hardcode credentials. Do not log passwords. Use HTTPS for network calls.
- **Comments**: Write clear, concise comments explaining why, not just what the code does.
- **Documentation**: Update `README.md` when behavior, flags or output change.

## Coding Standards

### Bash (`script.sh`)

- Follow ShellCheck; CI runs `shellcheck -S warning -x script.sh tests/test_script.sh`
- Use `local` for function variables and quote all expansions
- Use LF line endings
- Keep functions free of side effects where possible so they can be unit-tested by sourcing the script

### PowerShell (`script.ps1`)

- Follow PSScriptAnalyzer; CI runs `Invoke-ScriptAnalyzer -Path ./script.ps1 -Severity Error,Warning`
- Use approved verbs and singular nouns in function names that match the `Verb-Noun` pattern (for example `Get-FreeSpace`, `Backup-File`)
- Do not override built-in cmdlets (for example, use `Write-PBLog`, not `Write-Log`)
- Use `-LiteralPath` for user-supplied paths
- Use LF line endings

## Naming Conventions

- **Windows scripts**: `Verb-Noun.ps1`
- **Linux scripts**: `snake_case` functions in `script.sh`
- **Branches**: `fix/`, `feat/`, `docs/` prefixes (e.g. `fix/ip-validation`)

## Testing

Run the checks locally before opening a pull request:

```bash
# Linux / macOS / Git Bash
bash -n script.sh tests/test_script.sh
shellcheck -S warning -x script.sh tests/test_script.sh
bash tests/test_script.sh
```

```powershell
# Windows PowerShell
powershell -NoProfile -ExecutionPolicy Bypass -File tests/test_script.ps1
```

- Test scripts on their target OS
- Verify error handling with invalid inputs (empty values, bad paths, injection attempts)
- Add a test for every bug fix so the issue cannot regress
- CI runs the workflow in `.github/workflows/` on every pull request

## Pull Request Process

1. Submit your PR with a clear title and description
2. Explain what changed and how it was tested
3. Respond to review comments promptly
4. Keep PRs focused; avoid mixing unrelated changes
5. Make sure all CI checks pass before requesting review

## Documentation Requirements

Every change that affects users must include:

- **README.md** updates for new commands, options, output or limits
- **Header comments** in the script describing purpose and requirements
- **Examples** for new features

## Security Considerations

- Never include API keys, passwords or connection strings
- Use appropriate OS security features (UAC for Windows, sudo for Linux)
- Use only HTTPS endpoints for network operations

---

Thank you for contributing to PowerBash! Your improvements make system administration easier for everyone.
