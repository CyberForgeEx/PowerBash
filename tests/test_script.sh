#!/usr/bin/env bash
# Automated tests for PowerBash script.sh
# Runs on Linux/macOS and Git Bash (Windows). No external test framework needed.
#
# Usage: bash tests/test_script.sh

# SC2034/SC2317: globals and helpers are used by sourced script.sh and by
# dynamic test_* dispatch in main().
# shellcheck disable=SC2034,SC2317

set -u

TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "${TEST_DIR}/.." && pwd)"
SCRIPT="${REPO_DIR}/script.sh"

TESTS_RUN=0
TESTS_FAILED=0
CURRENT_TEST=""

WORK_DIR="$(mktemp -d)"
cleanup() {
    rm -rf "$WORK_DIR" 2>/dev/null || true
}
trap cleanup EXIT

# ---------------------------------------------------------------------------
# Test harness helpers
# ---------------------------------------------------------------------------

fail() {
    TESTS_FAILED=$((TESTS_FAILED + 1))
    printf '  FAIL [%s]: %s\n' "$CURRENT_TEST" "$1"
}

pass() {
    :
}

assert_eq() {
    local expected="$1" actual="$2" label="${3:-value}"
    if [[ "$expected" == "$actual" ]]; then
        pass
    else
        fail "${label}: expected [$expected], got [$actual]"
    fi
}

assert_rc() {
    local expected="$1" actual="$2" label="${3:-exit code}"
    assert_eq "$expected" "$actual" "$label"
}

assert_contains() {
    local haystack="$1" needle="$2" label="${3:-output}"
    if [[ "$haystack" == *"$needle"* ]]; then
        pass
    else
        fail "${label}: missing [$needle] in output"
    fi
}

assert_not_contains() {
    local haystack="$1" needle="$2" label="${3:-output}"
    if [[ "$haystack" != *"$needle"* ]]; then
        pass
    else
        fail "${label}: unexpected [$needle] in output"
    fi
}

assert_file_exists() {
    if [[ -e "$1" ]]; then pass; else fail "expected file to exist: $1"; fi
}

assert_file_missing() {
    if [[ ! -e "$1" ]]; then pass; else fail "expected file to not exist: $1"; fi
}

json_valid() {
    local json="$1"
    local py=""
    py=$(find_python 2>/dev/null) || return 1
    printf '%s' "$json" | "$py" -c 'import json,sys; json.load(sys.stdin)' >/dev/null 2>&1
}

json_get() {
    local json="$1" path="$2"
    local py=""
    py=$(find_python 2>/dev/null) || return 1
    printf '%s' "$json" | "$py" -c '
import json, sys

data = json.load(sys.stdin)
for part in sys.argv[1].split("."):
    if isinstance(data, list):
        data = data[int(part)]
    else:
        data = data.get(part)
    if data is None:
        break
if data is None:
    print("")
elif isinstance(data, bool):
    print("true" if data else "false")
elif isinstance(data, float):
    print(f"{data:.2f}")
else:
    print(data)
' "$path"
}

# Run script.sh as a subprocess with isolated log directory
run_cli() {
    POWERBASH_LOG_DIR="${WORK_DIR}/logs" bash "$SCRIPT" "$@" 2>&1
}

# Run script.sh and capture only stdout (for JSON output checks)
run_cli_stdout() {
    POWERBASH_LOG_DIR="${WORK_DIR}/logs" bash "$SCRIPT" "$@" 2>/dev/null
}

# ---------------------------------------------------------------------------
# Load functions from script.sh for unit tests
# ---------------------------------------------------------------------------
# shellcheck source=/dev/null
source "$SCRIPT"

# Avoid writing logs during unit tests
LOG_FILE="/dev/null"
NO_COLOR=1
PB_JSON=0
PB_YES=0
PB_DRY_RUN=0
PB_ALL=0
PB_KEEP=0
PB_ALGO=""
PB_CHECK=""
PB_PASSWORD_STDIN=0
PB_PDF_PASSWORD=""
PB_EXCLUDES=()

# ---------------------------------------------------------------------------
# Unit tests: validation
# ---------------------------------------------------------------------------

test_validate_ip_valid_ipv4() {
    local ip
    for ip in 8.8.8.8 0.0.0.0 255.255.255.255 192.168.1.1 1.2.3.4; do
        if validate_ip "$ip"; then pass; else fail "expected valid IPv4: $ip"; fi
    done
}

test_validate_ip_invalid_ipv4() {
    local ip
    for ip in "" 8.8.8 8.8.8.8.8 256.1.1.1 1.2.3.256 "8.8.8.8?fields=country" "8.8.8.8/24" "1.2.3.4 " "abc.def.ghi.jkl" "-1.2.3.4"; do
        if validate_ip "$ip"; then fail "expected invalid IPv4: [$ip]"; else pass; fi
    done
}

test_validate_ip_valid_ipv6() {
    local ip
    for ip in "::1" "2001:db8::1" "2001:4860:4860::8888" "fe80::1" "2001:0db8:85a3:0000:0000:8a2e:0370:7334" "::"; do
        if validate_ip "$ip"; then pass; else fail "expected valid IPv6: $ip"; fi
    done
}

test_validate_ip_invalid_ipv6() {
    local ip
    for ip in ":::" "2001:db8:::1" "gggg::1" "12345::1" "1:2:3:4:5:6:7" "1:2:3:4:5:6:7:8:9" "2001:db8::1::2"; do
        if validate_ip "$ip"; then fail "expected invalid IPv6: $ip"; else pass; fi
    done
}

test_json_escape() {
    assert_eq 'a\"b' "$(json_escape 'a"b')" "quote escaped"
    assert_eq 'a\\b' "$(json_escape 'a\b')" "backslash escaped"
    assert_eq 'line1\nline2' "$(json_escape $'line1\nline2')" "newline escaped"
}

test_json_extract() {
    local json='{"success":true,"ip":"8.8.8.8","connection":{"isp":"Google LLC"},"latitude":37.3393}'
    assert_eq "true" "$(json_extract "$json" "success")" "boolean"
    assert_eq "8.8.8.8" "$(json_extract "$json" "ip")" "string"
    assert_eq "Google LLC" "$(json_extract "$json" "connection.isp")" "nested"
    assert_eq "37.3393" "$(json_extract "$json" "latitude")" "number"
    assert_eq "" "$(json_extract "$json" "missing")" "missing key"
}

test_format_uptime() {
    assert_eq "0d 0h 0m" "$(format_uptime 0)" "zero"
    assert_eq "1d 1h 1m" "$(format_uptime 90061)" "one day"
    assert_eq "0d 0h 2m" "$(format_uptime 120)" "two minutes"
    assert_eq "0d 0h 0m" "$(format_uptime "bad")" "non numeric"
}

# ---------------------------------------------------------------------------
# Unit tests: /proc parsing (mocked is not needed - MSYS has /proc, Linux has /proc)
# ---------------------------------------------------------------------------

test_read_meminfo_kb() {
    PROC_ROOT="$WORK_DIR/proc_mem"
    mkdir -p "$PROC_ROOT"
    cat > "$PROC_ROOT/meminfo" <<'EOF'
MemTotal:       16395224 kB
MemFree:         7475444 kB
MemAvailable:    9966076 kB
SwapTotal:       6291456 kB
SwapFree:        6068016 kB
EOF
    assert_eq "16395224" "$(read_meminfo_kb MemTotal)" "MemTotal"
    assert_eq "9966076" "$(read_meminfo_kb MemAvailable)" "MemAvailable"
    assert_eq "0" "$(read_meminfo_kb NoSuchKey)" "missing key"
}

test_read_cpu_times() {
    PROC_ROOT="$WORK_DIR/proc_cpu"
    mkdir -p "$PROC_ROOT"
    printf 'cpu  100 0 50 800 10 5 5 0 0 0\ncpu0 100 0 50 800 10 5 5 0 0 0\n' > "$PROC_ROOT/stat"
    local out=""
    out=$(read_cpu_times)
    # total = 100+0+50+800+10+5+5+0 = 970, idle_all = 800+10 = 810
    assert_eq "970 810" "$out" "cpu times"
}

test_get_system_health_json() {
    PROC_ROOT="$WORK_DIR/proc_health"
    mkdir -p "$PROC_ROOT"
    cat > "$PROC_ROOT/meminfo" <<'EOF'
MemTotal:       16777216 kB
MemAvailable:    8388608 kB
SwapTotal:       4194304 kB
SwapFree:        3145728 kB
EOF
    printf 'cpu  100 0 50 800 10 5 5 0 0 0\n' > "$PROC_ROOT/stat"
    printf '1234.56 2000.00\n' > "$PROC_ROOT/uptime"
    printf '0.50 0.40 0.30 1/100 12345\n' > "$PROC_ROOT/loadavg"
    SAMPLE_INTERVAL=0
    PB_JSON=1
    local out=""
    out=$(get_system_health 2>/dev/null)
    PB_JSON=0
    if json_valid "$out"; then pass; else fail "health JSON invalid: $out"; fi
    assert_eq "50.00" "$(json_get "$out" memory_percent)" "memory percent"
    assert_eq "8.00" "$(json_get "$out" memory_used_gb)" "memory used"
    assert_eq "16.00" "$(json_get "$out" memory_total_gb)" "memory total"
    assert_eq "1.00" "$(json_get "$out" swap_used_gb)" "swap used"
    assert_eq "4.00" "$(json_get "$out" swap_total_gb)" "swap total"
    assert_eq "0.50" "$(json_get "$out" load_1)" "load1"
    assert_eq "1234" "$(json_get "$out" uptime_seconds)" "uptime"
}

test_get_system_health_missing_proc() {
    PROC_ROOT="$WORK_DIR/proc_empty"
    mkdir -p "$PROC_ROOT"
    local out="" rc=0
    out=$(get_system_health 2>&1) || rc=$?
    assert_rc 1 "$rc" "rc with missing proc"
    assert_contains "$out" "Unable to read CPU statistics" "error message"
}

# ---------------------------------------------------------------------------
# Unit tests: disk
# ---------------------------------------------------------------------------

test_get_free_space_warning() {
    local bin="$WORK_DIR/df_bin"
    mkdir -p "$bin"
    cat > "$bin/df" <<'EOF'
#!/bin/bash
echo "Filesystem 1024-blocks Used Available Capacity Mounted on"
echo "/dev/sda1 104857600 10485760 1048576 10% /"
EOF
    chmod +x "$bin/df"
    local old_path="$PATH"
    PATH="$bin:$PATH"
    THRESHOLD_GB=30
    PB_JSON=0
    local out=""
    out=$(get_free_space / 2>&1)
    PATH="$old_path"
    assert_contains "$out" "Free Space: 1.00 GB / Total: 100.00 GB" "disk summary"
    assert_contains "$out" "below 30 GB" "threshold warning"
}

test_get_free_space_json_no_warning() {
    local bin="$WORK_DIR/df_bin2"
    mkdir -p "$bin"
    cat > "$bin/df" <<'EOF'
#!/bin/bash
echo "Filesystem 1024-blocks Used Available Capacity Mounted on"
echo "/dev/sda1 104857600 10485760 52428800 10% /home"
EOF
    chmod +x "$bin/df"
    local old_path="$PATH"
    PATH="$bin:$PATH"
    THRESHOLD_GB=30
    PB_JSON=1
    local out=""
    out=$(get_free_space "$WORK_DIR" 2>/dev/null)
    PATH="$old_path"
    PB_JSON=0
    if json_valid "$out"; then pass; else fail "disk JSON invalid: $out"; fi
    assert_eq "50.00" "$(json_get "$out" free_gb)" "free gb"
    assert_eq "100.00" "$(json_get "$out" total_gb)" "total gb"
    assert_eq "10.00" "$(json_get "$out" used_percent)" "used pct"
    assert_eq "false" "$(json_get "$out" warning)" "no warning"
}

test_get_free_space_invalid_mount() {
    local out="" rc=0
    out=$(get_free_space /no/such/mount/point 2>&1) || rc=$?
    assert_rc 1 "$rc" "rc missing mount"
    assert_contains "$out" "Mount point does not exist" "error"
}

# ---------------------------------------------------------------------------
# Unit tests: hash
# ---------------------------------------------------------------------------

test_get_file_hash_known_value() {
    local f="$WORK_DIR/hashme.txt"
    printf 'hello world\n' > "$f"
    local expected=""
    expected=$(sha256sum "$f" | awk '{print $1}')
    PB_JSON=1
    local out=""
    out=$(get_file_hash "$f" 2>/dev/null)
    PB_JSON=0
    if json_valid "$out"; then pass; else fail "hash JSON invalid: $out"; fi
    assert_eq "$expected" "$(json_get "$out" hash)" "sha256 value"
    assert_eq "SHA256" "$(json_get "$out" algorithm)" "algorithm label"
    assert_eq "ok" "$(json_get "$out" status)" "status"
}

test_get_file_hash_check_match_and_mismatch() {
    local f="$WORK_DIR/check.txt"
    printf 'verify me\n' > "$f"
    local expected=""
    expected=$(sha256sum "$f" | awk '{print $1}')
    PB_JSON=0
    local rc=0
    get_file_hash "$f" sha256 "$expected" >/dev/null 2>&1 || rc=$?
    assert_rc 0 "$rc" "match rc"
    rc=0
    local out=""
    out=$(get_file_hash "$f" sha256 "0000000000000000000000000000000000000000000000000000000000000000" 2>&1) || rc=$?
    assert_rc 3 "$rc" "mismatch rc"
    assert_contains "$out" "Hash mismatch" "mismatch message"
}

test_get_file_hash_errors() {
    local rc=0
    get_file_hash "" >/dev/null 2>&1 || rc=$?
    assert_rc 1 "$rc" "empty path"

    rc=0
    get_file_hash "$WORK_DIR/does-not-exist.txt" >/dev/null 2>&1 || rc=$?
    assert_rc 1 "$rc" "missing file"

    local f="$WORK_DIR/algo.txt"
    printf 'x' > "$f"
    rc=0
    get_file_hash "$f" nope >/dev/null 2>&1 || rc=$?
    assert_rc 2 "$rc" "unsupported algorithm"

    rc=0
    PB_JSON=1
    local out=""
    out=$(get_file_hash "$f" md5 2>/dev/null) || rc=$?
    PB_JSON=0
    assert_rc 0 "$rc" "md5 rc"
    assert_eq "MD5" "$(json_get "$out" algorithm)" "md5 label"
}

# ---------------------------------------------------------------------------
# Unit tests: backup
# ---------------------------------------------------------------------------

list_zip_entries() {
    local zipfile="$1"
    if command -v unzip >/dev/null 2>&1; then
        unzip -Z1 "$zipfile" 2>/dev/null
    else
        local py=""
        py=$(find_python) || return 1
        "$py" -c 'import sys, zipfile; z=zipfile.ZipFile(sys.argv[1]); print("\n".join(z.namelist()))' "$zipfile"
    fi
}

test_backup_creates_zip_and_checksum() {
    local src="$WORK_DIR/backup_src"
    local dest="$WORK_DIR/backup_dest"
    mkdir -p "$src/sub"
    printf 'hello' > "$src/a.txt"
    printf 'world' > "$src/sub/b.txt"
    PB_JSON=0
    PB_EXCLUDES=()
    PB_KEEP=0
    local rc=0
    backup_files "$src" "$dest" >/dev/null 2>&1 || rc=$?
    assert_rc 0 "$rc" "backup rc"
    local zips=()
    local z=""
    for z in "$dest"/backup_*.zip; do
        [[ -f "$z" ]] && zips+=("$z")
    done
    assert_eq "1" "${#zips[@]}" "one zip created"
    local zipfile="${zips[0]:-}"
    assert_file_exists "$zipfile"
    assert_file_exists "${zipfile}.sha256"
    local entries=""
    entries=$(list_zip_entries "$zipfile")
    assert_contains "$entries" "backup_src/a.txt" "archive keeps relative root"
    assert_contains "$entries" "backup_src/sub/b.txt" "archive keeps nested files"
    local expected_hash actual_hash
    expected_hash=$(sha256sum "$zipfile" | awk '{print $1}')
    actual_hash=$(awk '{print $1}' "${zipfile}.sha256")
    assert_eq "$expected_hash" "$actual_hash" "checksum file matches archive"
}

test_backup_excludes_pattern() {
    local src="$WORK_DIR/excl_src"
    local dest="$WORK_DIR/excl_dest"
    mkdir -p "$src"
    printf 'keep' > "$src/keep.txt"
    printf 'skip' > "$src/skip.tmp"
    PB_EXCLUDES=("*.tmp")
    PB_KEEP=0
    PB_JSON=0
    local rc=0
    backup_files "$src" "${dest}/out.zip" >/dev/null 2>&1 || rc=$?
    PB_EXCLUDES=()
    assert_rc 0 "$rc" "backup rc"
    local entries=""
    entries=$(list_zip_entries "${dest}/out.zip")
    assert_contains "$entries" "keep.txt" "kept file present"
    assert_not_contains "$entries" "skip.tmp" "excluded file absent"
}

test_backup_refuses_destination_inside_source() {
    local src="$WORK_DIR/inside_src"
    mkdir -p "$src"
    printf 'x' > "$src/file.txt"
    PB_EXCLUDES=()
    local out="" rc=0
    out=$(backup_files "$src" "$src/nested/backup.zip" 2>&1) || rc=$?
    assert_rc 1 "$rc" "dest inside source rc"
    assert_contains "$out" "must not be inside the source" "error message"
}

test_backup_dry_run_and_overwrite_protection() {
    local src="$WORK_DIR/dry_src"
    local dest="$WORK_DIR/dry_dest"
    mkdir -p "$src"
    printf 'x' > "$src/file.txt"
    PB_EXCLUDES=()
    PB_DRY_RUN=1
    PB_JSON=0
    local out="" rc=0
    out=$(backup_files "$src" "$dest" 2>&1) || rc=$?
    PB_DRY_RUN=0
    assert_rc 0 "$rc" "dry run rc"
    assert_contains "$out" "Dry run" "dry run message"
    assert_file_missing "${dest}/missing.zip"
    local any=""
    any=$(ls "$dest"/backup_*.zip 2>/dev/null)
    assert_eq "" "$any" "dry run wrote no archive"

    # Explicit existing zip should be refused without --yes
    mkdir -p "$dest"
    printf 'old' > "$dest/custom.zip"
    PB_YES=0
    rc=0
    out=$(backup_files "$src" "$dest/custom.zip" 2>&1) || rc=$?
    assert_rc 1 "$rc" "overwrite refused rc"
    assert_contains "$out" "already exists" "overwrite message"

    PB_YES=1
    rc=0
    backup_files "$src" "$dest/custom.zip" >/dev/null 2>&1 || rc=$?
    PB_YES=0
    assert_rc 0 "$rc" "overwrite with yes rc"
}

test_backup_keep_prunes_old() {
    local src="$WORK_DIR/keep_src"
    local dest="$WORK_DIR/keep_dest"
    mkdir -p "$src" "$dest"
    printf 'x' > "$src/file.txt"
    local i
    for i in 1 2 3; do
        printf 'old' > "$dest/backup_2020010${i}_000000.zip"
        printf 'old' > "$dest/backup_2020010${i}_000000.zip.sha256"
        touch -t 202001010000 "$dest/backup_2020010${i}_000000.zip"
    done
    PB_EXCLUDES=()
    PB_KEEP=2
    PB_YES=1
    local rc=0
    backup_files "$src" "$dest" >/dev/null 2>&1 || rc=$?
    PB_KEEP=0
    PB_YES=0
    assert_rc 0 "$rc" "backup rc"
    local count=0
    local f=""
    for f in "$dest"/backup_*.zip; do
        [[ -f "$f" ]] && count=$((count + 1))
    done
    assert_eq "2" "$count" "kept newest 2 backups"
}

test_backup_missing_source() {
    local out="" rc=0
    out=$(backup_files "$WORK_DIR/nope_src" "$WORK_DIR/nope_dest" 2>&1) || rc=$?
    assert_rc 1 "$rc" "missing source rc"
    assert_contains "$out" "Source path does not exist" "error message"
}

# ---------------------------------------------------------------------------
# Unit tests: network and IP lookup (mock curl)
# ---------------------------------------------------------------------------

test_get_network_stats_parses_proc_net_dev() {
    PROC_ROOT="$WORK_DIR/proc_net"
    mkdir -p "$PROC_ROOT/net"
    cat > "$PROC_ROOT/net/dev" <<'EOF'
Inter-|   Receive                                                |  Transmit
 face |bytes    packets errs drop fifo frame compressed multicast|bytes    packets errs drop fifo colls carrier compressed
    lo: 1234567    100    0    0    0     0          0         0  1234567    100    0    0    0     0       0          0
  eth0: 104857600    5000    0    0    0     0          0         0 52428800    3000    0    0    0     0       0          0
EOF
    PB_JSON=1
    local out=""
    out=$(get_network_stats 2>/dev/null)
    PB_JSON=0
    if json_valid "$out"; then pass; else fail "net JSON invalid: $out"; fi
    assert_eq "eth0" "$(json_get "$out" 0.interface)" "iface name"
    assert_eq "104857600" "$(json_get "$out" 0.rx_bytes)" "rx bytes"
    assert_eq "100.00" "$(json_get "$out" 0.rx_mb)" "rx mb"
    assert_eq "50.00" "$(json_get "$out" 0.tx_mb)" "tx mb"
}

test_get_ip_info_invalid_rejected() {
    local out="" rc=0
    out=$(get_ip_info "8.8.8.8?fields=foo" 2>&1) || rc=$?
    assert_rc 1 "$rc" "invalid ip rc"
    assert_contains "$out" "Invalid IP address" "error message"
}

test_get_ip_info_uses_https_and_parses_response() {
    local bin="$WORK_DIR/curl_bin"
    mkdir -p "$bin"
    local argsfile="$WORK_DIR/curl_args.txt"
    cat > "$bin/curl" <<EOF
#!/bin/bash
printf '%s\n' "\$@" > "$argsfile"
cat <<'JSON'
{"success":true,"ip":"8.8.8.8","type":"IPv4","country":"United States","region":"California","city":"San Jose","latitude":37.3393939,"longitude":-121.8949553,"connection":{"isp":"Google LLC","org":"Google LLC"}}
JSON
EOF
    chmod +x "$bin/curl"
    local old_path="$PATH"
    PATH="$bin:$PATH"
    PB_JSON=1
    local out=""
    out=$(get_ip_info 8.8.8.8 2>/dev/null)
    PATH="$old_path"
    PB_JSON=0
    if json_valid "$out"; then pass; else fail "ip JSON invalid: $out"; fi
    assert_eq "8.8.8.8" "$(json_get "$out" ip)" "ip"
    assert_eq "San Jose" "$(json_get "$out" city)" "city"
    assert_eq "Google LLC" "$(json_get "$out" isp)" "isp"
    local args=""
    args=$(cat "$argsfile")
    assert_contains "$args" "https://ipwho.is/8.8.8.8?fields=" "https API URL"
    assert_contains "$args" "--max-time" "curl timeout"
}

test_get_ip_info_failure_response() {
    local bin="$WORK_DIR/curl_bin_fail"
    mkdir -p "$bin"
    cat > "$bin/curl" <<'EOF'
#!/bin/bash
echo '{"success":false,"message":"Invalid IP address"}'
EOF
    chmod +x "$bin/curl"
    local old_path="$PATH"
    PATH="$bin:$PATH"
    local out="" rc=0
    out=$(get_ip_info 8.8.8.8 2>&1) || rc=$?
    PATH="$old_path"
    assert_rc 1 "$rc" "api failure rc"
    assert_contains "$out" "Invalid IP address" "api message shown"
}

# ---------------------------------------------------------------------------
# Unit tests: PDF protection (stub qpdf)
# ---------------------------------------------------------------------------

test_protect_pdf_validation() {
    local rc=0
    protect_pdf "" >/dev/null 2>&1 || rc=$?
    assert_rc 1 "$rc" "empty path"

    rc=0
    protect_pdf "$WORK_DIR/missing.pdf" >/dev/null 2>&1 || rc=$?
    assert_rc 1 "$rc" "missing file"

    local txt="$WORK_DIR/notpdf.txt"
    printf 'x' > "$txt"
    rc=0
    protect_pdf "$txt" >/dev/null 2>&1 || rc=$?
    assert_rc 1 "$rc" "wrong extension"
}

test_protect_pdf_with_stub() {
    local dir="$WORK_DIR/pdf_test"
    mkdir -p "$dir/bin"
    printf '%%PDF-1.4 test' > "$dir/doc.pdf"
    cat > "$dir/bin/qpdf" <<'EOF'
#!/bin/bash
a=("$@"); n=${#a[@]}; cp "${a[$((n-2))]}" "${a[$((n-1))]}"
EOF
    chmod +x "$dir/bin/qpdf"
    local old_path="$PATH"
    PATH="$dir/bin:$PATH"
    PB_PDF_PASSWORD="secret"
    PB_JSON=0
    local rc=0
    protect_pdf "$dir/doc.pdf" >/dev/null 2>&1 || rc=$?
    PB_PDF_PASSWORD=""
    PATH="$old_path"
    assert_rc 0 "$rc" "pdf rc"
    assert_file_exists "$dir/doc_protected.pdf"
}

# ---------------------------------------------------------------------------
# Unit tests: kill process (spawned helper process, exact name)
# ---------------------------------------------------------------------------

spawn_named_process() {
    # Start a long-running process whose /proc/<pid>/stat comm is exactly $1.
    # Prints the PID on success; returns 1 if no reliable method is available.
    local name="$1"
    local secs="${2:-60}"
    local dir="$WORK_DIR/kill_test"
    mkdir -p "$dir"

    # Method 1: copy the sleep binary under the requested name.
    # Verify it actually stays alive (multi-call binaries may exit when argv[0]
    # is not a known applet).
    local sleep_bin=""
    sleep_bin=$(command -v sleep) || sleep_bin=""
    if [[ -n "$sleep_bin" ]]; then
        cp "$sleep_bin" "$dir/$name" 2>/dev/null || true
        chmod +x "$dir/$name" 2>/dev/null || true
        "$dir/$name" "$secs" >/dev/null 2>&1 &
        local bg1=$!
        sleep 0.3
        if kill -0 "$bg1" 2>/dev/null; then
            printf '%s' "$bg1"
            return 0
        fi
        wait "$bg1" 2>/dev/null || true
        rm -f "$dir/$name" 2>/dev/null || true
    fi

    # Method 2 (Linux): use Python prctl(PR_SET_NAME) to set the process name.
    local py=""
    py=$(find_python 2>/dev/null) || py=""
    if [[ -n "$py" ]]; then
        "$py" -c 'import ctypes, sys, time
name = sys.argv[1].encode()[:15]
try:
    libc = ctypes.CDLL("libc.so.6")
    if libc.prctl(15, ctypes.c_char_p(name), 0, 0, 0) != 0:
        sys.exit(1)
except Exception:
    sys.exit(1)
time.sleep(float(sys.argv[2]))' "$name" "$secs" >/dev/null 2>&1 &
        local bg2=$!
        sleep 0.4
        if kill -0 "$bg2" 2>/dev/null; then
            printf '%s' "$bg2"
            return 0
        fi
        wait "$bg2" 2>/dev/null || true
    fi

    return 1
}

test_kill_process_cancel_and_force() {
    PROC_ROOT="/proc"
    local bg=""
    bg=$(spawn_named_process pbkilltest 60) || {
        printf 'skip test_kill_process_cancel_and_force: cannot spawn named helper process\n'
        return 0
    }

    # Cancel on "n" keeps process alive
    PB_YES=0
    local out="" rc=0
    out=$(echo "n" | kill_process pbkilltest 2>&1) || rc=$?
    assert_rc 1 "$rc" "cancel rc"
    assert_contains "$out" "Cancelled" "cancel message"
    if kill -0 "$bg" 2>/dev/null; then pass; else fail "process died on cancel"; fi

    # --yes terminates it
    PB_YES=1
    rc=0
    out=$(kill_process pbkilltest 2>&1) || rc=$?
    PB_YES=0
    assert_rc 0 "$rc" "kill rc"
    assert_contains "$out" "Terminated process" "kill message"
    sleep 0.2
    if kill -0 "$bg" 2>/dev/null; then
        fail "process still alive"
        kill -KILL "$bg" 2>/dev/null || true
    else
        pass
    fi
    wait "$bg" 2>/dev/null || true
}

test_kill_process_rejects_bad_names() {
    local rc=0
    kill_process "" >/dev/null 2>&1 || rc=$?
    assert_rc 1 "$rc" "empty name"
    rc=0
    kill_process "../bad" >/dev/null 2>&1 || rc=$?
    assert_rc 1 "$rc" "path name"
}

# ---------------------------------------------------------------------------
# Unit tests: logs
# ---------------------------------------------------------------------------

test_write_log_format_and_file() {
    LOG_FILE="$WORK_DIR/test.log"
    : > "$LOG_FILE"
    PB_JSON=0
    write_log "test message" SUCCESS >/dev/null
    local content=""
    content=$(cat "$LOG_FILE")
    if [[ "$content" =~ ^\[[0-9]{4}-[0-9]{2}-[0-9]{2}\ [0-9]{2}:[0-9]{2}:[0-9]{2}\]\ \[SUCCESS\]\ test\ message$ ]]; then pass; else fail "log format: $content"; fi
    LOG_FILE="/dev/null"
}

test_prune_logs_retention() {
    local d="$WORK_DIR/log_prune"
    mkdir -p "$d"
    : > "$d/POWERBASH_20200101.log"
    : > "$d/POWERBASH_20990101.log"
    touch -t 202001010000 "$d/POWERBASH_20200101.log"
    ( LOG_DIR="$d"; LOG_RETENTION_DAYS=30; prune_logs )
    assert_file_missing "$d/POWERBASH_20200101.log"
    assert_file_exists "$d/POWERBASH_20990101.log"
}

test_init_runtime_sets_log_permissions() {
    local d="$WORK_DIR/perm_logs"
    ( LOG_DIR="$d"; LOG_FILE=""; LOG_RETENTION_DAYS=30; PB_JSON=0; init_runtime )
    local f=""
    f="$d/POWERBASH_$(date +%Y%m%d).log"
    assert_file_exists "$f"
    case "$(uname -s)" in
        MINGW*|MSYS*|CYGWIN*) pass ;;
        *)
            local perm=""
            perm=$(stat -c '%a' "$f" 2>/dev/null)
            assert_eq "600" "$perm" "log file permissions"
            ;;
    esac
}

# ---------------------------------------------------------------------------
# CLI tests
# ---------------------------------------------------------------------------

test_cli_version_and_help() {
    local out="" rc=0
    out=$(run_cli --version) || rc=$?
    assert_rc 0 "$rc" "version rc"
    assert_contains "$out" "PowerBash 1.1.0" "version text"

    rc=0
    out=$(run_cli --help) || rc=$?
    assert_rc 0 "$rc" "help rc"
    assert_contains "$out" "script.sh [options] <command>" "usage line"
}

test_cli_unknown_command_and_option() {
    local rc=0 out=""
    out=$(run_cli bogus 2>&1) || rc=$?
    assert_rc 2 "$rc" "unknown command rc"
    rc=0
    out=$(run_cli --nope 2>&1) || rc=$?
    assert_rc 2 "$rc" "unknown option rc"
    rc=0
    out=$(run_cli hash 2>&1) || rc=$?
    assert_rc 1 "$rc" "hash without file rc"
}

test_cli_hash_json_and_check() {
    local f="$WORK_DIR/cli_hash.txt"
    printf 'cli hash test\n' > "$f"
    local expected=""
    expected=$(sha256sum "$f" | awk '{print $1}')
    local out="" rc=0
    out=$(run_cli_stdout --json hash "$f") || rc=$?
    assert_rc 0 "$rc" "hash json rc"
    if json_valid "$out"; then pass; else fail "hash json invalid: $out"; fi
    assert_eq "$expected" "$(json_get "$out" hash)" "hash value"

    rc=0
    out=$(run_cli_stdout --json hash "$f" --check "$expected") || rc=$?
    assert_rc 0 "$rc" "check match rc"
    assert_eq "match" "$(json_get "$out" status)" "status match"

    rc=0
    out=$(run_cli_stdout --json hash "$f" --check "deadbeef") || rc=$?
    assert_rc 3 "$rc" "check mismatch rc"
    assert_eq "mismatch" "$(json_get "$out" status)" "status mismatch"
}

test_cli_backup_json_and_dry_run() {
    local src="$WORK_DIR/cli_src"
    local dest="$WORK_DIR/cli_dest"
    mkdir -p "$src"
    printf 'data' > "$src/data.txt"
    local out="" rc=0
    out=$(run_cli_stdout --json backup "$src" "$dest") || rc=$?
    assert_rc 0 "$rc" "backup json rc"
    if json_valid "$out"; then pass; else fail "backup json invalid: $out"; fi
    local dest_file=""
    dest_file=$(json_get "$out" destination)
    assert_file_exists "$dest_file"
    assert_file_exists "${dest_file}.sha256"

    rc=0
    out=$(run_cli_stdout --json --dry-run backup "$src" "$dest") || rc=$?
    assert_rc 0 "$rc" "dry run rc"
    if json_valid "$out"; then pass; else fail "dry run json invalid: $out"; fi
    assert_eq "true" "$(json_get "$out" dry_run)" "dry_run flag"
}

test_cli_health_json() {
    local out="" rc=0
    out=$(POWERBASH_SAMPLE_INTERVAL=0.1 run_cli_stdout --json health) || rc=$?
    assert_rc 0 "$rc" "health json rc"
    if json_valid "$out"; then pass; else fail "health stdout not pure JSON: $out"; fi
    assert_eq "" "$(json_get "$out" cpu_percent | grep -v '^[0-9]')" "cpu is numeric"
}

test_cli_ip_rejects_injection() {
    local out="" rc=0
    out=$(run_cli ip "10.0.0.1&foo=bar") || rc=$?
    assert_rc 1 "$rc" "injection rc"
    assert_contains "$out" "Invalid IP address" "error"
}

test_interactive_eof_exits_cleanly() {
    local out="" rc=0
    local start="" end="" elapsed=""
    start=$(date +%s)
    out=$(POWERBASH_LOG_DIR="${WORK_DIR}/logs" timeout 10 bash "$SCRIPT" < /dev/null 2>&1) || rc=$?
    end=$(date +%s)
    elapsed=$((end - start))
    assert_rc 0 "$rc" "eof exit rc"
    assert_contains "$out" "=== System Utility Script ===" "menu shown"
    if (( elapsed <= 5 )); then pass; else fail "eof exit took ${elapsed}s (possible loop)"; fi
    local logf=""
    logf=$(ls "${WORK_DIR}/logs"/POWERBASH_*.log 2>/dev/null | head -n 1)
    if [[ -n "$logf" ]]; then
        local line_count=0
        line_count=$(wc -l < "$logf" | tr -d '[:space:]')
        if (( line_count <= 10 )); then pass; else fail "log grew to ${line_count} lines on EOF (possible loop)"; fi
    fi
}

test_menu_has_all_nine_options() {
    local out=""
    out=$(show_menu)
    local n
    for n in 1 2 3 4 5 6 7 8 9; do
        assert_contains "$out" "$n. " "menu option $n"
    done
    assert_contains "$out" "4. PDF Password Protection" "pdf option present"
    assert_contains "$out" "9. Exit" "exit option present"
}

test_real_df_disk_check() {
    local out="" rc=0
    local json_only=""
    json_only=$(POWERBASH_LOG_DIR="${WORK_DIR}/logs" bash "$SCRIPT" --json disk / 2>/dev/null) || rc=$?
    assert_rc 0 "$rc" "disk / rc"
    if json_valid "$json_only"; then pass; else fail "disk json invalid: $json_only"; fi
    if [[ "$(json_get "$json_only" total_gb)" =~ ^[0-9]+([.][0-9]+)?$ ]]; then pass; else fail "total_gb numeric"; fi
}

# ---------------------------------------------------------------------------
# Runner
# ---------------------------------------------------------------------------

run_test() {
    local fn="$1"
    CURRENT_TEST="$fn"
    TESTS_RUN=$((TESTS_RUN + 1))
    local before="$TESTS_FAILED"
    "$fn"
    if (( TESTS_FAILED == before )); then
        printf 'ok   %s\n' "$fn"
    else
        printf 'FAIL %s\n' "$fn"
    fi
}

main() {
    if [[ ! -f "$SCRIPT" ]]; then
        echo "script.sh not found at $SCRIPT" >&2
        exit 1
    fi

    local test_fn=""
    for test_fn in $(declare -F | awk '{print $3}' | grep '^test_' | sort); do
        run_test "$test_fn"
    done

    printf '\n%d tests, %d failed\n' "$TESTS_RUN" "$TESTS_FAILED"
    if (( TESTS_FAILED > 0 )); then
        exit 1
    fi
    exit 0
}

main "$@"
