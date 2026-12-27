<h1 align="center">
   PowerBash - Cross-Platform System Utility Scripts
</h1>

A unified system administration toolkit for Windows (PowerShell) and Linux (Bash). PowerBash offers process management, system health monitoring, disk space checking, file hashing, IP geolocation lookup, network statistics, ZIP backups with checksums, and PDF password protection from a single menu or a scriptable CLI.

**Current Version:** 1.1.0
**Supported Platforms:** Windows 10+, Linux (Ubuntu, Debian, etc.)

---

## Overview

PowerBash provides the same commands, the same 9-item menu and the same log format on both platforms, so scripts and habits transfer between Windows and Linux.

### Key Highlights

- **Cross-Platform**: Same commands, menu and options on Windows and Linux
- **Interactive or Scriptable**: Menu-driven interface plus non-interactive subcommands with `--json` output
- **Safe Defaults**: Confirmation before destructive actions, strict input validation, HTTPS API calls, atomic backups
- **Logging**: Timestamped daily logs with 30-day retention
- **Tested**: Automated test suites and CI for both scripts

---

## Requirements

### Windows (PowerShell Version)

| Requirement | Details |
|------------|---------|
| Operating System | Windows 10/11 or later |
| PowerShell | Version 5.1 or later (7.x recommended) |
| Administrative Privileges | Only for `kill` and other operations on protected resources |
| tar.exe | Included in Windows 10 1803+; required for `--exclude` backup patterns |
| qpdf | Optional - only needed for PDF password protection |
| Internet Connection | Required for IP geolocation lookup |

**Optional Dependency:**
- **qpdf**: For PDF password protection
  - Install via Chocolatey: `choco install qpdf`
  - Download from: https://github.com/qpdf/qpdf/releases

### Linux (Bash Version)

| Requirement | Details |
|------------|---------|
| Operating System | Ubuntu 18.04+, Debian 10+, or equivalent |
| Bash | Version 4.0 or later (usually pre-installed) |
| Root/Sudo Access | Only for `kill` on processes you do not own |
| Standard Utilities | coreutils (usually pre-installed); `curl`, `zip`, `qpdf` optional |
| Internet Connection | Required for IP geolocation lookup |

**Optional Commands:**
```bash
# Needed for optional features
sudo apt-get install -y curl zip qpdf
```

`zip` is optional on Linux: when it is missing, backups fall back to Python's `zipfile` module if Python 3 is installed.

---

## Installation

### Windows Installation

```powershell
git clone https://github.com/CyberForgeEx/PowerBash.git
cd PowerBash

# Allow local scripts to run (once per user)
Set-ExecutionPolicy -Scope CurrentUser -ExecutionPolicy RemoteSigned

# Run the interactive menu
.\script.ps1

# Or run a single command
.\script.ps1 health
```

### Linux Installation

```bash
git clone https://github.com/CyberForgeEx/PowerBash.git
cd PowerBash
chmod +x script.sh

# Run the interactive menu
./script.sh

# Or run a single command
./script.sh health
```

---

## Usage

### Interactive Menu

Run the script without arguments to start the menu. Both versions display the same options:

```
=== System Utility Script ===
1. Kill Process
2. System Health Check
3. Free Space Monitoring
4. PDF Password Protection
5. Retrieve File Hash
6. IP Location Lookup
7. Get Network Stats
8. Backup Files
9. Exit
=========

Enter your choice (1-9):
```

Closing the input (Ctrl+D / end of file) exits the menu cleanly.

### Command Line Interface

Every feature is also available as a subcommand:

```bash
script.sh  [options] <command> [args]      # Linux
script.ps1 [options] <command> [args]      # Windows
```

| Command | Description |
|---------|-------------|
| `kill <name>` | Terminate processes by exact name (confirmation required; `--yes` to skip) |
| `health` | Show CPU, memory, swap, load average / uptime |
| `disk [drive\|mount]` | Show free space for one drive/mount (default `C:` / `/`) or `--all` |
| `hash <file>` | Calculate a file hash; `--algorithm` and `--check` supported |
| `ip <address>` | Look up IPv4/IPv6 geolocation via https://ipwho.is |
| `net` | Show network interface RX/TX statistics |
| `backup <source> [dest]` | Create a timestamped ZIP backup with a `.sha256` checksum file |
| `pdf <file>` | Encrypt a PDF with qpdf (AES-256) |
| `help` | Show usage |

### Options

| Option | Description |
|--------|-------------|
| `--json` | Emit machine-readable JSON on stdout; logs go to stderr |
| `--yes`, `-y` | Assume yes (skip confirmations and allow overwriting existing backups) |
| `--dry-run`, `-n` | Show what a backup would do without writing anything |
| `--all`, `-a` | With `disk`: check all drives / filesystems |
| `--no-color` | Disable colored output |
| `--algorithm ALGO` | Hash algorithm: `sha256` (default), `sha1`, `md5`, `sha512` |
| `--check HASH` | Compare the computed hash with an expected value |
| `--keep N` | With `backup`: keep only the N newest `backup_*.zip` files in the destination |
| `--exclude PATTERN` | With `backup`: exclude files matching the pattern (repeatable) |
| `--interval SECONDS` | With `health`: CPU sampling interval (default `1`) |
| `--password-stdin` | With `pdf`: read the password from standard input |
| `--version`, `-V` | Show version |
| `--help`, `-h` | Show usage |

### Exit Codes

| Code | Meaning |
|------|---------|
| 0 | Success |
| 1 | Error (missing file, API failure, permission denied, ...) |
| 2 | Usage error (unknown command or option) |
| 3 | Hash mismatch (`hash --check`) |

### Examples

```bash
# Linux
./script.sh health
./script.sh --json disk / --all
./script.sh hash /path/to/file.pdf --algorithm sha256 --check a1b2c3...
./script.sh backup /home/user/documents /mnt/backup --exclude '*.tmp' --keep 5
./script.sh --json backup /home/user/documents

# Windows
.\script.ps1 health
.\script.ps1 --json disk C:
.\script.ps1 hash C:\file.iso --check a1b2c3...
.\script.ps1 backup C:\Users\me\Documents D:\Backups --exclude '*.tmp' --keep 5
.\script.ps1 --yes kill notepad
```

---

## Features

### 1. Kill Process
**Description:** Terminate running processes by exact name.
- Lists matching processes and asks for confirmation (`--yes` / `-Force` skips it)
- Never targets the script's own process, its parent, or PID 1
- Linux sends `SIGTERM` first and escalates to `SIGKILL` after 5 seconds
- Windows requires elevation only if the process is protected

**Example:**
```
Terminate 1 process(es) named 'notepad'? [y/N]: y
[2026-01-17 14:30:00] [SUCCESS] Terminated process: notepad (PID: 1234)
```

### 2. System Health Check
**Description:** Sample CPU usage over a short interval and report memory, swap, load average and uptime (Windows reports uptime; Linux also reports load average).

**Example Output:**
```
[2026-01-17 14:30:15] [SUCCESS] CPU Usage: 13.5%
[2026-01-17 14:30:15] [SUCCESS] Memory Usage: 68.10% (10.65 GB used of 15.64 GB)
[2026-01-17 14:30:15] [SUCCESS] Swap Usage: 0.15 GB used of 6.00 GB
[2026-01-17 14:30:15] [SUCCESS] Load Average: 1.11, 1.02, 0.90
[2026-01-17 14:30:15] [SUCCESS] Uptime: 0d 10h 6m (36405s)
```

### 3. Free Space Monitoring
**Description:** Check available disk space with a warning when free space is below the threshold (default 30 GB, set with `POWERBASH_THRESHOLD_GB`).
- Windows: enter a drive letter (`C:` or `C`); use `disk --all` for every drive
- Linux: enter a mount point (default `/`); use `disk --all` for all local filesystems

**Example:**
```
[2026-01-17 14:30:30] [SUCCESS] Mount Point: / - Free Space: 256.00 GB / Total: 512.00 GB (50.0% used, 50.0% free)
```

### 4. PDF Password Protection
**Description:** Encrypt PDF files with AES-256 using qpdf. Available on both Windows and Linux.
- Password input is hidden; you are asked to confirm it
- Creates a new file with a `_protected` suffix; the original is unchanged
- Note: the password is passed to `qpdf` as a command-line argument, so it can be visible in the process list while qpdf runs

**Example:**
```
Enter password for PDF: ****
Confirm password: ****
[2026-01-17 14:31:30] [SUCCESS] PDF protected successfully: C:\Documents\report_protected.pdf
```

### 5. Retrieve File Hash
**Description:** Calculate SHA-256 (or SHA-1, MD5, SHA-512) hashes and optionally verify them.

**Example:**
```
[2026-01-17 14:30:45] [SUCCESS] File: /home/user/documents/file.pdf
[2026-01-17 14:30:45] [SUCCESS] SHA256 Hash: a1b2c3...
[2026-01-17 14:30:45] [SUCCESS] Hash matches expected value
```

### 6. IP Location Lookup
**Description:** Retrieve geolocation data using the HTTPS API at https://ipwho.is.
- Strict IPv4/IPv6 validation before the request (blocks URL/query injection)
- 10 second request timeout

**Example:**
```
[2026-01-17 14:30:45] [SUCCESS] IP: 8.8.8.8
[2026-01-17 14:30:45] [SUCCESS] Location: San Jose, California, United States
[2026-01-17 14:30:45] [SUCCESS] ISP: Google LLC
[2026-01-17 14:30:45] [SUCCESS] Longitude and Latitude: -121.8949553, 37.3393939
```

**Data Provided:**
- IP address, address family (IPv4/IPv6)
- Country, region, city
- ISP and organization
- Latitude / longitude

### 7. Get Network Stats
**Description:** View active network interfaces and their cumulative RX/TX byte counters.
- Linux reads `/proc/net/dev` (falls back to `ip -s link` / `ifconfig`)
- Windows uses `Get-NetAdapter` / `Get-NetAdapterStatistics` (falls back to `System.Net.NetworkInformation`)

**Example (both platforms):**
```
[2026-01-17 14:30:45] [SUCCESS] Interface: eth0 - RX: 100.00 MB, TX: 50.00 MB
```

### 8. Backup Files
**Description:** Create ZIP backups with automatic timestamps, checksums and optional retention.
- Destination directory: a `backup_YYYYmmdd_HHMMSS.zip` file is created inside it
- Explicit `*.zip` path: honored; refuses to overwrite an existing file unless `--yes`
- Refuses a destination inside the source path
- Archive stores paths relative to the source's parent directory
- Written atomically (temporary file, then renamed)
- A `.sha256` checksum file is written next to the archive
- `--exclude PATTERN` (repeatable) and `--keep N` are supported
- Windows uses `tar.exe` (with exclude support); when unavailable it falls back to `Compress-Archive` (no excludes, 2 GB limit in PowerShell 5.1)

**Example:**
```
[2026-01-17 14:31:15] [SUCCESS] Backup created successfully: /mnt/backup/backup_20260117_143115.zip
[2026-01-17 14:31:15] [SUCCESS] Checksum saved: /mnt/backup/backup_20260117_143115.zip.sha256
```

---

## Functions Reference

### Windows (PowerShell)

| Function | Purpose | Type |
|----------|---------|------|
| `Test-Admin` | Verify administrative privileges | Helper |
| `Write-PBLog` | Log messages with timestamps | Helper |
| `Stop-ProcessByName` | Terminate processes by exact name | Core |
| `Get-SystemHealth` | Monitor CPU/Memory/Swap/Uptime | Monitoring |
| `Get-FreeSpace` | Check disk space | Monitoring |
| `Protect-Pdf` | Encrypt PDF with password | File Ops |
| `Get-FileHashValue` | Calculate and verify file hashes | File Ops |
| `Get-IPInfo` | IP geolocation lookup | Network |
| `Get-NetworkStat` | Network interface stats | Network |
| `Backup-File` | Create ZIP backups | Backup |
| `Show-Menu` | Display menu interface | UI |
| `Invoke-PBCli` | Parse options and dispatch commands | CLI |

### Linux (Bash)

| Function | Purpose | Type |
|----------|---------|------|
| `validate_ip` | Validate IPv4/IPv6 addresses | Helper |
| `write_log` | Log messages with timestamps | Helper |
| `command_exists` | Check if a command is available | Helper |
| `kill_process` | Terminate processes by exact name | Core |
| `get_system_health` | Monitor CPU/Memory/Swap/Load/Uptime | Monitoring |
| `get_free_space` | Check disk space | Monitoring |
| `protect_pdf` | Encrypt PDF with password | File Ops |
| `get_file_hash` | Calculate and verify file hashes | File Ops |
| `get_ip_info` | IP geolocation lookup | Network |
| `get_network_stats` | Network interface stats | Network |
| `backup_files` | Create ZIP backups | Backup |
| `show_menu` | Display menu interface | UI |
| `invoke_cli` | Parse options and dispatch commands | CLI |

---

## Logging

All operations are logged to timestamped daily log files.

### Log Location

**Windows:**
```
<script directory>\Logs\POWERBASH_YYYYMMDD.log
```

**Linux:**
```
<script directory>/Logs/POWERBASH_YYYYMMDD.log
```

Logs older than 30 days are deleted automatically (`POWERBASH_LOG_RETENTION_DAYS`).

### Log Format

```
[YYYY-MM-DD HH:MM:SS] [LEVEL] Message
[2026-01-17 14:30:00] [INFO] PowerBash Utility Script started on Windows
[2026-01-17 14:30:15] [SUCCESS] Terminated process: notepad (PID: 1234)
[2026-01-17 14:30:30] [WARNING] Free space is below 30 GB!
[2026-01-17 14:30:45] [ERROR] File not found: C:\nonexistent\file.txt
```

### Log Levels

- **[INFO]**: Informational messages (Cyan)
- **[SUCCESS]**: Successful operations (Green)
- **[WARNING]**: Warning messages (Yellow)
- **[ERROR]**: Error messages (Red)

With `--json`, logs go to stderr so stdout stays valid JSON.

---

## Configuration

Environment variables override the defaults on both platforms:

| Variable | Default | Description |
|----------|---------|-------------|
| `POWERBASH_LOG_DIR` | `<script dir>/Logs` | Log directory |
| `POWERBASH_LOG_RETENTION_DAYS` | `30` | Delete `POWERBASH_*.log` older than N days (0 disables) |
| `POWERBASH_BACKUP_DIR` | `~/Backups` (`%USERPROFILE%\Backups`) | Default backup directory |
| `POWERBASH_THRESHOLD_GB` | `30` | Free space warning threshold in GB |
| `POWERBASH_SAMPLE_INTERVAL` | `1` | CPU sampling interval in seconds |
| `POWERBASH_PDF_PASSWORD` | unset | Linux only: PDF password (prefer `--password-stdin` or the prompt) |

---

## Security Considerations

- **Least Privilege**: Root/Administrator is only needed for operations on protected processes or files; read-only commands run as a normal user
- **Input Validation**: IP addresses, drive letters, process names and file paths are validated before use
- **HTTPS**: IP geolocation uses https://ipwho.is
- **PDF Encryption**: Uses qpdf AES-256; the password is passed as a command-line argument and may be visible in the process list while qpdf runs
- **Log Files**: Contain operation history; store securely
- **Password Handling**: Passwords are hidden on input and never written to logs

---

## Limitations

| Limitation | Impact | Workaround |
|-----------|--------|-----------|
| Process termination fails if OS-protected | Cannot kill system processes | Run elevated or use Task Manager / systemd |
| IP geolocation requires internet | No lookup without connection | Ensure internet connectivity |
| Large file operations are slow | Backup of 10GB+ takes time | Run during off-hours |
| Network stats are cumulative counters | Not a live rate | Sample twice and compare |
| Windows backup excludes need `tar.exe` | `--exclude` unavailable on old Windows | Use Windows 10 1803+ |
| PowerShell 5.1 `Compress-Archive` limit | No fallback for >2 GB archives | Use PowerShell 7 or install tar.exe |
| PDF protection requires qpdf | Feature unavailable without tool | Install qpdf |

---

## Platform Comparison

| Feature | Windows | Linux |
|---------|---------|-------|
| Kill Process | Yes | Yes |
| System Health | Yes | Yes |
| Disk Space Check | Yes | Yes |
| PDF Protection | Yes* | Yes* |
| File Hash | Yes | Yes |
| IP Geolocation | Yes | Yes |
| Network Stats | Yes | Yes |
| Backup Files | Yes | Yes |
| Checksum for backups | Yes | Yes |
| Non-interactive CLI + `--json` | Yes | Yes |

*Requires qpdf installation

---

## File Structure

```
PowerBash/
├── script.ps1                  # Windows PowerShell version
├── script.sh                   # Linux Bash version
├── tests/
│   ├── test_script.ps1         # PowerShell tests (30 tests)
│   └── test_script.sh          # Bash tests (43 tests)
├── .github/workflows/
│   ├── bash.yml                # ShellCheck + bash tests on Ubuntu
│   └── powershell.yml          # PSScriptAnalyzer + PowerShell tests on Windows
├── README.md                   # This file
├── Contributing.md             # Contribution guidelines
├── LICENSE                     # MIT License
└── Logs/                       # Log directory (created automatically, git-ignored)
    └── POWERBASH*.log          # Daily log files
```

---

## Testing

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

CI runs these checks on every push and pull request.

---

## License

This script is provided under the MIT License. See [LICENSE](LICENSE) for details.

---

## Support

### Reporting Bugs

When reporting issues, please include:
- Operating System and version
- PowerShell/Bash version
- Error message or log excerpt
- Steps to reproduce
- Expected vs. actual behavior

---

## Examples & Use Cases

### Use Case 1: System Maintenance Routine
```bash
# Linux
./script.sh health
./script.sh disk /
./script.sh net
```

### Use Case 2: File Verification
```bash
./script.sh hash /path/to/file.iso --check a1b2c3d4...
```

### Use Case 3: Automated Daily Backup
```bash
# crontab entry (no interactive menu needed)
0 22 * * * /home/user/PowerBash/script.sh --json backup /home/user/documents /mnt/backup --keep 7
```

```powershell
# Windows Task Scheduler action
powershell.exe -NoProfile -ExecutionPolicy Bypass -File C:\PowerBash\script.ps1 --json backup C:\Users\me\Documents D:\Backups --keep 7
```

### Use Case 4: Network Diagnostics
```bash
./script.sh ip 8.8.8.8
./script.sh net
```

### Use Case 5: Process Management
```bash
./script.sh kill firefox        # asks for confirmation
./script.sh --yes kill firefox  # non-interactive
```

---

## Version History

| Version | Date | Changes |
|---------|------|---------|
| 1.1.0 | 2026-12-27 | Non-interactive CLI with `--json`, HTTPS IP lookup, validated inputs, safe confirmation-based process termination, atomic backups with checksums/excludes/retention, Linux PDF protection, logging fixes, tests and CI |
| 1.0.0 | 2025-10-17 | Initial release with 8 core features |

---

## Acknowledgments

- **ipwho.is**: Free HTTPS geolocation API
- **qpdf**: PDF encryption tool

---

## Related Resources

### Documentation
- [PowerShell Documentation](https://docs.microsoft.com/en-us/powershell/)
- [Bash Manual](https://www.gnu.org/software/bash/manual/)
- [qpdf Documentation](https://qpdf.readthedocs.io/)

---

<p align="right">
   <i>Last Updated: December 2026</i>
</br>
   <i>Maintained by: Vasan Dilaksan</i>
</p>
