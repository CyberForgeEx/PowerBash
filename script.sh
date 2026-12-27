#!/usr/bin/env bash
################################################################################
# PowerBash - System Utility Script for Linux (Bash)
# Version: 1.1.0
# Description: System administration utilities for Linux (health, disk, hash,
#              IP lookup, network stats, backups, PDF protection)
# Requirements: Bash 4.0+, coreutils; optional: curl, zip, qpdf, python3
################################################################################

set -o pipefail

PB_VERSION="1.1.0"

# ---------------------------------------------------------------------------
# Configuration (override with environment variables)
# ---------------------------------------------------------------------------
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LOG_DIR="${POWERBASH_LOG_DIR:-${SCRIPT_DIR}/Logs}"
BACKUP_DIR="${POWERBASH_BACKUP_DIR:-${HOME}/Backups}"
PROC_ROOT="${POWERBASH_PROC_ROOT:-/proc}"
THRESHOLD_GB="${POWERBASH_THRESHOLD_GB:-30}"
LOG_RETENTION_DAYS="${POWERBASH_LOG_RETENTION_DAYS:-30}"
SAMPLE_INTERVAL="${POWERBASH_SAMPLE_INTERVAL:-1}"

if [[ ! "$THRESHOLD_GB" =~ ^[0-9]+([.][0-9]+)?$ ]]; then
    THRESHOLD_GB=30
fi
if [[ ! "$LOG_RETENTION_DAYS" =~ ^[0-9]+$ ]]; then
    LOG_RETENTION_DAYS=30
fi

LOG_FILE=""

# Runtime flags (set by CLI options / interactive menu)
PB_JSON=0
PB_YES=0
PB_DRY_RUN=0
PB_ALL=0
PB_KEEP=0
PB_ALGO=""
PB_CHECK=""
PB_PASSWORD_STDIN=0
PB_PDF_PASSWORD="${POWERBASH_PDF_PASSWORD:-}"
PB_EXCLUDES=()

# Network stat accumulation
PB_NET_FOUND=0
PB_NET_JSON_ITEMS=""

# Color codes (cleared at runtime when output is not a terminal)
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
NC='\033[0m'

# ---------------------------------------------------------------------------
# Runtime / logging helpers
# ---------------------------------------------------------------------------

prune_logs() {
    [[ -n "${LOG_DIR:-}" && -d "$LOG_DIR" ]] || return 0
    [[ "$LOG_RETENTION_DAYS" =~ ^[0-9]+$ ]] || return 0
    (( LOG_RETENTION_DAYS > 0 )) || return 0
    find "$LOG_DIR" -maxdepth 1 -type f -name 'POWERBASH_*.log' \
        -mtime +"$LOG_RETENTION_DAYS" -delete 2>/dev/null || true
}

init_runtime() {
    if [[ ! -t 1 || -n "${NO_COLOR:-}" ]]; then
        RED=''; GREEN=''; YELLOW=''; CYAN=''; NC=''
    fi

    if [[ -z "$LOG_FILE" ]]; then
        if mkdir -p "$LOG_DIR" 2>/dev/null; then
            LOG_FILE="${LOG_DIR}/POWERBASH_$(date +%Y%m%d).log"
        else
            printf 'Warning: Could not create log directory %s. Logs will not be saved.\n' "$LOG_DIR" >&2
            LOG_FILE="/dev/null"
        fi
    fi

    if [[ "$LOG_FILE" != "/dev/null" ]]; then
        ( umask 077; : >> "$LOG_FILE" ) 2>/dev/null || true
        chmod 600 "$LOG_FILE" 2>/dev/null || true
    fi

    prune_logs
}

# Write a log message to console (stdout) and to the daily log file.
# In JSON mode console logging goes to stderr so stdout stays valid JSON.
write_log() {
    local message="$1"
    local level="${2:-INFO}"
    local timestamp
    timestamp=$(date '+%Y-%m-%d %H:%M:%S')
    local log_message="[$timestamp] [$level] $message"

    if [[ -n "$LOG_FILE" && "$LOG_FILE" != "/dev/null" ]]; then
        printf '%s\n' "$log_message" >> "$LOG_FILE" 2>/dev/null || true
    fi

    local color=""
    case "$level" in
        ERROR)   color="$RED" ;;
        WARNING) color="$YELLOW" ;;
        INFO)    color="$CYAN" ;;
        SUCCESS) color="$GREEN" ;;
    esac

    if (( PB_JSON == 1 )); then
        printf '%s\n' "$log_message" >&2
    else
        printf '%b%s%b\n' "$color" "$log_message" "$NC"
    fi
}

emit_json() {
    printf '%s\n' "$1"
}

json_escape() {
    local s="$1"
    s="${s//\\/\\\\}"
    s="${s//\"/\\\"}"
    s="${s//$'\n'/\\n}"
    s="${s//$'\r'/\\r}"
    s="${s//$'\t'/\\t}"
    printf '%s' "$s"
}

# Check if a command exists
command_exists() {
    command -v "$1" >/dev/null 2>&1
}

# Find a working Python 3 interpreter
find_python() {
    local c
    for c in python3 python; do
        if command_exists "$c" && "$c" -c 'import json, zipfile' >/dev/null 2>&1; then
            printf '%s' "$c"
            return 0
        fi
    done
    return 1
}

# Extract a value from a JSON document by dotted path.
# Uses Python when available; falls back to sed/grep parsing.
json_extract() {
    local json="$1"
    local path="$2"
    local key="${2##*.}"
    local py=""
    py=$(find_python) || py=""
    if [[ -n "$py" ]]; then
        printf '%s' "$json" | "$py" -c '
import json, sys
try:
    data = json.load(sys.stdin)
    for part in sys.argv[1].split("."):
        if isinstance(data, dict):
            data = data.get(part)
        else:
            data = None
            break
    if data is None:
        print("")
    elif isinstance(data, bool):
        print("true" if data else "false")
    else:
        print(data)
except Exception:
    print("")
' "$path" 2>/dev/null
        return 0
    fi
    local val=""
    val=$(printf '%s' "$json" | sed -n "s/.*\"${key}\"[[:space:]]*:[[:space:]]*\"\([^\"]*\)\".*/\1/p" | head -n 1)
    if [[ -z "$val" ]]; then
        val=$(printf '%s' "$json" | sed -n "s/.*\"${key}\"[[:space:]]*:[[:space:]]*\([^,}[:space:]]*\).*/\1/p" | head -n 1)
    fi
    printf '%s' "$val"
}

# ---------------------------------------------------------------------------
# Input helpers
# ---------------------------------------------------------------------------

prompt_input() {
    local __var="$1"
    local __prompt="$2"
    local __value=""
    IFS= read -r -p "$__prompt" __value || return 1
    printf -v "$__var" '%s' "$__value"
    return 0
}

prompt_secret() {
    local __var="$1"
    local __prompt="$2"
    local __value=""
    if ! IFS= read -r -s -p "$__prompt" __value; then
        printf '\n'
        return 1
    fi
    printf '\n'
    printf -v "$__var" '%s' "$__value"
    return 0
}

eof_exit_message() {
    printf '\n'
    write_log "Input closed. Exiting." INFO
}

# ---------------------------------------------------------------------------
# Validation
# ---------------------------------------------------------------------------

validate_ip() {
    local ip="$1"
    if [[ -z "$ip" || ${#ip} -gt 45 ]]; then
        return 1
    fi
    # Only allow characters valid in IPv4/IPv6 addresses (blocks URL injection)
    if [[ ! "$ip" =~ ^[0-9A-Fa-f:.]+$ ]]; then
        return 1
    fi

    if [[ "$ip" =~ ^([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})$ ]]; then
        local o
        for o in "${BASH_REMATCH[@]:1}"; do
            (( 10#$o <= 255 )) || return 1
        done
        return 0
    fi

    if [[ "$ip" == *:* ]]; then
        if [[ "$ip" == *":::"* ]]; then
            return 1
        fi
        local colons="${ip//[^:]/}"
        (( ${#colons} <= 7 )) || return 1
        local without_double="${ip//::/}"
        if (( ${#ip} - ${#without_double} > 2 )); then
            return 1
        fi
        local group
        local -a groups=()
        local IFS=':'
        read -r -a groups <<< "$ip"
        IFS=$' \t\n'
        for group in "${groups[@]}"; do
            [[ -z "$group" ]] && continue
            [[ "$group" =~ ^[0-9A-Fa-f]{1,4}$ ]] || return 1
        done
        if [[ "$ip" != *"::"* ]]; then
            local -a parts=()
            IFS=':'
            read -r -a parts <<< "$ip"
            IFS=$' \t\n'
            (( ${#parts[@]} == 8 )) || return 1
        fi
        return 0
    fi

    return 1
}

# ---------------------------------------------------------------------------
# Process management
# ---------------------------------------------------------------------------

list_pids_by_name() {
    local name="$1"
    [[ -z "$name" ]] && return 1
    if command_exists pgrep; then
        pgrep -x -- "$name" 2>/dev/null
        return 0
    fi
    local stat_file pid s
    for stat_file in "$PROC_ROOT"/[0-9]*/stat; do
        [[ -r "$stat_file" ]] || continue
        pid="${stat_file#"${PROC_ROOT}"/}"
        pid="${pid%%/*}"
        s=$(<"$stat_file") || continue
        if [[ "$s" =~ ^([0-9]+)\ \((.*)\)\ [A-Z]\ [0-9]+\  ]]; then
            if [[ "${BASH_REMATCH[2]}" == "$name" ]]; then
                printf '%s\n' "$pid"
            fi
        fi
    done
    return 0
}

process_comm() {
    local pid="$1"
    local s=""
    if [[ -r "$PROC_ROOT/$pid/stat" ]]; then
        s=$(<"$PROC_ROOT/$pid/stat")
        if [[ "$s" =~ ^[0-9]+\ \((.*)\)\ [A-Z]\  ]]; then
            printf '%s' "${BASH_REMATCH[1]}"
            return 0
        fi
    fi
    ps -p "$pid" -o comm= 2>/dev/null | head -n 1
    return 0
}

kill_process() {
    local process_name="${1:-}"
    if [[ -z "$process_name" ]]; then
        write_log "Process name cannot be empty" ERROR
        return 1
    fi
    if [[ "$process_name" == */* || ${#process_name} -gt 128 ]]; then
        write_log "Invalid process name: $process_name" ERROR
        return 1
    fi

    local -a pids=()
    local pid
    while IFS= read -r pid; do
        [[ -z "$pid" ]] && continue
        [[ "$pid" =~ ^[0-9]+$ ]] || continue
        if [[ "$pid" == "$$" || "$pid" == "$PPID" || "$pid" == "1" ]]; then
            continue
        fi
        pids+=("$pid")
    done < <(list_pids_by_name "$process_name")

    if (( ${#pids[@]} == 0 )); then
        write_log "No process found with exact name: $process_name" ERROR
        return 1
    fi

    local comm
    for pid in "${pids[@]}"; do
        comm=$(process_comm "$pid")
        [[ -z "$comm" ]] && comm="$process_name"
        write_log "Found process: $comm (PID: $pid)" INFO
    done

    if (( PB_YES == 0 )); then
        local confirm=""
        if ! prompt_input confirm "Terminate ${#pids[@]} process(es) named '$process_name'? [y/N]: "; then
            eof_exit_message
            return 1
        fi
        if [[ ! "$confirm" =~ ^[Yy]([Ee][Ss])?$ ]]; then
            write_log "Cancelled." INFO
            return 1
        fi
    fi

    local failed=0
    for pid in "${pids[@]}"; do
        comm=$(process_comm "$pid")
        [[ -z "$comm" ]] && comm="$process_name"
        if kill -TERM "$pid" 2>/dev/null; then
            local waited=0
            while kill -0 "$pid" 2>/dev/null && (( waited < 50 )); do
                sleep 0.1
                waited=$((waited + 1))
            done
            if kill -0 "$pid" 2>/dev/null; then
                if kill -KILL "$pid" 2>/dev/null; then
                    write_log "Force-killed process: $comm (PID: $pid)" SUCCESS
                else
                    write_log "Could not terminate process: $comm (PID: $pid)" ERROR
                    failed=1
                fi
            else
                write_log "Terminated process: $comm (PID: $pid)" SUCCESS
            fi
        else
            write_log "Could not terminate process with PID: $pid (permission denied?)" WARNING
            failed=1
        fi
    done
    return "$failed"
}

# ---------------------------------------------------------------------------
# System monitoring
# ---------------------------------------------------------------------------

read_cpu_times() {
    local statfile="${PROC_ROOT}/stat"
    local line=""
    [[ -r "$statfile" ]] || return 1
    line=$(head -n 1 "$statfile" 2>/dev/null)
    [[ "$line" =~ ^cpu[[:space:]] ]] || return 1
    local -a f=()
    read -r -a f <<< "$line"
    local user="${f[1]:-0}" nice="${f[2]:-0}" sys="${f[3]:-0}" idle="${f[4]:-0}"
    local iowait="${f[5]:-0}" irq="${f[6]:-0}" softirq="${f[7]:-0}" steal="${f[8]:-0}"
    local idle_all=$(( idle + iowait ))
    local total=$(( user + nice + sys + idle + iowait + irq + softirq + steal ))
    printf '%s %s\n' "$total" "$idle_all"
}

read_meminfo_kb() {
    local key="$1"
    local file="${PROC_ROOT}/meminfo"
    local line=""
    local val=""
    [[ -r "$file" ]] || return 1
    line=$(grep -E "^${key}:" "$file" 2>/dev/null | head -n 1)
    if [[ -z "$line" ]]; then
        printf '0'
        return 0
    fi
    val=$(awk '{print $2}' <<< "$line")
    [[ "$val" =~ ^[0-9]+$ ]] || val=0
    printf '%s' "$val"
}

format_uptime() {
    local secs="${1%%.*}"
    [[ "$secs" =~ ^[0-9]+$ ]] || secs=0
    local d=$(( secs / 86400 ))
    local h=$(( (secs % 86400) / 3600 ))
    local m=$(( (secs % 3600) / 60 ))
    printf '%dd %dh %dm' "$d" "$h" "$m"
}

get_system_health() {
    write_log "Fetching system health information..." INFO

    local t1="" i1="" t2="" i2=""
    if ! read -r t1 i1 < <(read_cpu_times) || [[ -z "$t1" ]]; then
        write_log "Unable to read CPU statistics from ${PROC_ROOT}/stat" ERROR
        return 1
    fi

    local interval="$SAMPLE_INTERVAL"
    if [[ ! "$interval" =~ ^[0-9]*[.]?[0-9]+$ ]]; then
        interval=1
    fi
    sleep "$interval" 2>/dev/null || sleep 1

    if ! read -r t2 i2 < <(read_cpu_times) || [[ -z "$t2" ]]; then
        write_log "Unable to read CPU statistics from ${PROC_ROOT}/stat" ERROR
        return 1
    fi

    local dt=$(( t2 - t1 ))
    local di=$(( i2 - i1 ))
    local cpu=""
    cpu=$(awk -v dt="$dt" -v di="$di" 'BEGIN { if (dt <= 0) print "0.0"; else printf "%.1f", (1 - di / dt) * 100 }')

    local mem_total_kb mem_avail_kb mem_free_kb mem_buffers_kb mem_cached_kb mem_swap_total_kb mem_swap_free_kb
    mem_total_kb=$(read_meminfo_kb MemTotal) || mem_total_kb=0
    if [[ "$mem_total_kb" == "0" ]]; then
        write_log "Unable to read memory statistics from ${PROC_ROOT}/meminfo" ERROR
        return 1
    fi
    mem_avail_kb=$(read_meminfo_kb MemAvailable) || mem_avail_kb=0
    if [[ "$mem_avail_kb" == "0" ]]; then
        mem_free_kb=$(read_meminfo_kb MemFree) || mem_free_kb=0
        mem_buffers_kb=$(read_meminfo_kb Buffers) || mem_buffers_kb=0
        mem_cached_kb=$(read_meminfo_kb Cached) || mem_cached_kb=0
        mem_avail_kb=$(( mem_free_kb + mem_buffers_kb + mem_cached_kb ))
    fi
    mem_swap_total_kb=$(read_meminfo_kb SwapTotal) || mem_swap_total_kb=0
    mem_swap_free_kb=$(read_meminfo_kb SwapFree) || mem_swap_free_kb=0

    local mem_pct mem_used_gb mem_total_gb swap_used_gb swap_total_gb
    mem_pct=$(awk -v t="$mem_total_kb" -v a="$mem_avail_kb" 'BEGIN { if (t <= 0) print "0.00"; else printf "%.2f", ((t - a) / t) * 100 }')
    mem_total_gb=$(awk -v kb="$mem_total_kb" 'BEGIN { printf "%.2f", kb / 1048576 }')
    mem_used_gb=$(awk -v kb="$(( mem_total_kb - mem_avail_kb ))" 'BEGIN { printf "%.2f", kb / 1048576 }')
    swap_total_gb=$(awk -v kb="$mem_swap_total_kb" 'BEGIN { printf "%.2f", kb / 1048576 }')
    swap_used_gb=$(awk -v kb="$(( mem_swap_total_kb - mem_swap_free_kb ))" 'BEGIN { printf "%.2f", kb / 1048576 }')

    local uptime_sec="0" load1="0.00" load5="0.00" load15="0.00"
    if [[ -r "${PROC_ROOT}/uptime" ]]; then
        read -r uptime_sec _ < "${PROC_ROOT}/uptime" || true
    fi
    if [[ -r "${PROC_ROOT}/loadavg" ]]; then
        read -r load1 load5 load15 _ < "${PROC_ROOT}/loadavg" || true
    fi
    [[ "$uptime_sec" =~ ^[0-9]+([.][0-9]+)?$ ]] || uptime_sec="0"
    uptime_sec="${uptime_sec%%.*}"
    local uptime_human
    uptime_human=$(format_uptime "$uptime_sec")

    local swap_configured=0
    if awk -v t="$mem_swap_total_kb" 'BEGIN { exit !(t > 0) }'; then
        swap_configured=1
    fi

    if (( PB_JSON == 1 )); then
        emit_json "$(printf '{"cpu_percent":%s,"memory_percent":%s,"memory_used_gb":%s,"memory_total_gb":%s,"swap_used_gb":%s,"swap_total_gb":%s,"load_1":%s,"load_5":%s,"load_15":%s,"uptime_seconds":%s}' \
            "$cpu" "$mem_pct" "$mem_used_gb" "$mem_total_gb" "$swap_used_gb" "$swap_total_gb" \
            "${load1:-0.00}" "${load5:-0.00}" "${load15:-0.00}" "${uptime_sec:-0}")"
    else
        write_log "CPU Usage: ${cpu}%" SUCCESS
        write_log "Memory Usage: ${mem_pct}% (${mem_used_gb} GB used of ${mem_total_gb} GB)" SUCCESS
        if (( swap_configured == 1 )); then
            write_log "Swap Usage: ${swap_used_gb} GB used of ${swap_total_gb} GB" SUCCESS
        else
            write_log "Swap: not configured" INFO
        fi
        write_log "Load Average: ${load1:-0.00}, ${load5:-0.00}, ${load15:-0.00}" SUCCESS
        write_log "Uptime: ${uptime_human} (${uptime_sec}s)" SUCCESS
    fi
    return 0
}

get_free_space() {
    local mount_point="${1:-/}"
    if [[ -z "$mount_point" ]]; then
        write_log "Mount point cannot be empty" ERROR
        return 1
    fi
    if [[ ! -e "$mount_point" ]]; then
        write_log "Mount point does not exist: $mount_point" ERROR
        return 1
    fi

    local df_out=""
    if ! df_out=$(df -Pk "$mount_point" 2>/dev/null) || [[ -z "$df_out" ]]; then
        write_log "Could not query disk usage for: $mount_point" ERROR
        return 1
    fi

    local line=""
    line=$(printf '%s\n' "$df_out" | tail -n 1)
    local total_kb="" used_kb="" avail_kb="" _pct=""
    read -r total_kb used_kb avail_kb _pct < <(printf '%s\n' "$line" | awk '{ print $(NF-4), $(NF-3), $(NF-2), $(NF-1) }')
    if [[ ! "$total_kb" =~ ^[0-9]+$ || ! "$avail_kb" =~ ^[0-9]+$ || ! "$used_kb" =~ ^[0-9]+$ || "$total_kb" -eq 0 ]]; then
        write_log "Could not parse disk usage for: $mount_point" ERROR
        return 1
    fi

    local total_gb free_gb used_pct free_pct warning=0
    total_gb=$(awk -v kb="$total_kb" 'BEGIN { printf "%.2f", kb / 1048576 }')
    free_gb=$(awk -v kb="$avail_kb" 'BEGIN { printf "%.2f", kb / 1048576 }')
    used_pct=$(awk -v u="$used_kb" -v t="$total_kb" 'BEGIN { printf "%.1f", (u / t) * 100 }')
    free_pct=$(awk -v a="$avail_kb" -v t="$total_kb" 'BEGIN { printf "%.1f", (a / t) * 100 }')
    if awk -v f="$free_gb" -v th="$THRESHOLD_GB" 'BEGIN { exit !(f < th) }'; then
        warning=1
    fi

    if (( PB_JSON == 1 )); then
        local warn_json="false"
        (( warning == 1 )) && warn_json="true"
        emit_json "$(printf '{"mount":"%s","total_gb":%s,"free_gb":%s,"used_percent":%s,"free_percent":%s,"threshold_gb":%s,"warning":%s}' \
            "$(json_escape "$mount_point")" "$total_gb" "$free_gb" "$used_pct" "$free_pct" "$THRESHOLD_GB" "$warn_json")"
    else
        write_log "Mount Point: $mount_point - Free Space: ${free_gb} GB / Total: ${total_gb} GB (${used_pct}% used, ${free_pct}% free)" SUCCESS
        if (( warning == 1 )); then
            write_log "Warning: Free space is below ${THRESHOLD_GB} GB!" WARNING
        fi
    fi
    return 0
}

get_all_disks() {
    local fs_out=""
    if ! fs_out=$(df -Pk -x tmpfs -x devtmpfs -x squashfs -x overlay 2>/dev/null) || [[ -z "$fs_out" ]]; then
        write_log "Could not query filesystems" ERROR
        return 1
    fi
    local mount
    local rc=0
    while IFS= read -r mount; do
        [[ -z "$mount" ]] && continue
        get_free_space "$mount" || rc=1
    done < <(printf '%s\n' "$fs_out" | awk 'NR > 1 { print $6 }')
    return "$rc"
}

# ---------------------------------------------------------------------------
# File operations
# ---------------------------------------------------------------------------

get_file_hash() {
    local file_path="${1:-}"
    local algorithm="${2:-sha256}"
    local expected="${3:-}"

    if [[ -z "$file_path" ]]; then
        write_log "File path cannot be empty" ERROR
        return 1
    fi
    if [[ ! -e "$file_path" ]]; then
        write_log "File not found: $file_path" ERROR
        return 1
    fi
    if [[ ! -f "$file_path" ]]; then
        write_log "Not a regular file: $file_path" ERROR
        return 1
    fi
    if [[ ! -r "$file_path" ]]; then
        write_log "File is not readable: $file_path" ERROR
        return 1
    fi

    local algo="${algorithm,,}"
    local tool="" label=""
    case "$algo" in
        sha256) tool="sha256sum"; label="SHA256" ;;
        sha1)   tool="sha1sum";   label="SHA1" ;;
        md5)    tool="md5sum";    label="MD5" ;;
        sha512) tool="sha512sum"; label="SHA512" ;;
        *)
            write_log "Unsupported algorithm: $algorithm (supported: sha256, sha1, md5, sha512)" ERROR
            return 2
            ;;
    esac

    if ! command_exists "$tool"; then
        write_log "$tool command not found" ERROR
        return 1
    fi

    local hash=""
    if ! hash=$("$tool" -- "$file_path" 2>/dev/null | awk '{print $1}') || [[ -z "$hash" ]]; then
        write_log "Failed to calculate hash for: $file_path" ERROR
        return 1
    fi

    local status="ok"
    if [[ -n "$expected" ]]; then
        local exp="${expected,,}"
        exp="${exp//[[:space:]]/}"
        local actual="${hash,,}"
        if [[ "$exp" == "$actual" ]]; then
            status="match"
        else
            status="mismatch"
        fi
    fi

    if (( PB_JSON == 1 )); then
        emit_json "$(printf '{"file":"%s","algorithm":"%s","hash":"%s","expected":"%s","status":"%s"}' \
            "$(json_escape "$file_path")" "$label" "$hash" "$(json_escape "$expected")" "$status")"
    else
        write_log "File: $file_path" SUCCESS
        write_log "${label} Hash: $hash" SUCCESS
        if [[ "$status" == "match" ]]; then
            write_log "Hash matches expected value" SUCCESS
        elif [[ "$status" == "mismatch" ]]; then
            write_log "Hash mismatch: expected ${expected}, got ${hash}" ERROR
        fi
    fi

    if [[ "$status" == "mismatch" ]]; then
        return 3
    fi
    return 0
}

file_sha256() {
    local file="$1"
    local py="" hash=""
    if command_exists sha256sum; then
        hash=$(sha256sum -- "$file" 2>/dev/null | awk '{print $1}')
    elif command_exists shasum; then
        hash=$(shasum -a 256 -- "$file" 2>/dev/null | awk '{print $1}')
    else
        py=$(find_python) || return 1
        hash=$("$py" -c '
import hashlib, sys
h = hashlib.sha256()
with open(sys.argv[1], "rb") as f:
    for block in iter(lambda: f.read(1048576), b""):
        h.update(block)
print(h.hexdigest())
' "$file" 2>/dev/null)
    fi
    [[ -n "$hash" ]] || return 1
    printf '%s' "$hash"
}

# ---------------------------------------------------------------------------
# Backups
# ---------------------------------------------------------------------------

create_zip_python() {
    local tmp="$1"
    local src_parent="$2"
    local src_base="$3"
    shift 3
    local py=""
    py=$(find_python) || return 1
    local py_tmp="$tmp"
    local py_parent="$src_parent"
    if command_exists cygpath; then
        py_tmp=$(cygpath -w -- "$tmp" 2>/dev/null) || py_tmp="$tmp"
        py_parent=$(cygpath -w -- "$src_parent" 2>/dev/null) || py_parent="$src_parent"
    fi
    "$py" - "$py_tmp" "$py_parent" "$src_base" "$@" <<'PY'
import fnmatch
import os
import sys
import zipfile

tmp, parent, base = sys.argv[1], sys.argv[2], sys.argv[3]
excludes = sys.argv[4:]
root = os.path.join(parent, base)

with zipfile.ZipFile(tmp, "w", zipfile.ZIP_DEFLATED) as zf:
    if os.path.isfile(root):
        zf.write(root, base)
    else:
        for dirpath, dirnames, filenames in os.walk(root):
            rel_dir = os.path.relpath(dirpath, parent).replace(os.sep, "/")
            zf.writestr(rel_dir.rstrip("/") + "/", "")
            kept = []
            for d in dirnames:
                rel = os.path.relpath(os.path.join(dirpath, d), parent).replace(os.sep, "/")
                if not any(fnmatch.fnmatch(d, p) or fnmatch.fnmatch(rel, p) for p in excludes):
                    kept.append(d)
            dirnames[:] = kept
            for fn in filenames:
                full = os.path.join(dirpath, fn)
                rel = os.path.relpath(full, parent).replace(os.sep, "/")
                if any(fnmatch.fnmatch(fn, p) or fnmatch.fnmatch(rel, p) for p in excludes):
                    continue
                zf.write(full, rel)
PY
}

prune_old_backups() {
    local dir="$1"
    local keep="$2"
    local current="$3"
    [[ "$keep" =~ ^[0-9]+$ ]] || return 0
    (( keep > 0 )) || return 0
    local -a files=()
    local entry=""
    while IFS= read -r entry; do
        [[ -n "$entry" ]] && files+=("$entry")
    done < <(ls -1t -- "$dir"/backup_*.zip 2>/dev/null)
    local i=0
    local old=""
    for old in "${files[@]}"; do
        i=$((i + 1))
        if (( i > keep )); then
            [[ "$old" == "$current" ]] && continue
            if rm -f -- "$old" "${old}.sha256" 2>/dev/null; then
                write_log "Removed old backup: $old" INFO
            fi
        fi
    done
}

backup_files() {
    local source_path="${1:-}"
    local destination="${2:-}"

    if [[ -z "$source_path" ]]; then
        write_log "Source path cannot be empty" ERROR
        return 1
    fi
    if [[ ! -e "$source_path" ]]; then
        write_log "Source path does not exist: $source_path" ERROR
        return 1
    fi

    local source_abs=""
    if command_exists realpath; then
        source_abs=$(realpath -m -- "$source_path" 2>/dev/null) || source_abs=""
    fi
    if [[ -z "$source_abs" ]]; then
        local sdir=""
        sdir=$(cd "$(dirname "$source_path")" 2>/dev/null && pwd) || {
            write_log "Invalid source path: $source_path" ERROR
            return 1
        }
        source_abs="${sdir%/}/$(basename "$source_path")"
    fi
    if [[ "$source_abs" == "/" ]]; then
        write_log "Refusing to back up the filesystem root" ERROR
        return 1
    fi
    local source_parent source_base
    source_parent=$(dirname "$source_abs")
    source_base=$(basename "$source_abs")

    # Resolve destination: directory or explicit .zip file path
    local target=""
    local dest_dir=""
    if [[ -z "$destination" ]]; then
        dest_dir="$BACKUP_DIR"
    elif [[ "$destination" == */ || -d "$destination" ]]; then
        dest_dir="$destination"
    elif [[ "${destination,,}" == *.zip ]]; then
        target="$destination"
        dest_dir=$(dirname "$target")
    else
        dest_dir="$destination"
    fi

    if [[ -n "$target" ]]; then
        local dest_abs=""
        if command_exists realpath; then
            dest_abs=$(realpath -m -- "$target" 2>/dev/null) || dest_abs=""
        fi
        if [[ -z "$dest_abs" ]]; then
            local tdir=""
            local tbase=""
            tdir=$(dirname "$target")
            tbase=$(basename "$target")
            if [[ "$tdir" == /* ]]; then
                dest_abs="${tdir%/}/$tbase"
            else
                dest_abs="$(pwd)/$tdir/$tbase"
            fi
        fi
        target="$dest_abs"
        dest_dir=$(dirname "$target")
    else
        local raw_dir="$dest_dir"
        local resolved=""
        if command_exists realpath; then
            resolved=$(realpath -m -- "$raw_dir" 2>/dev/null) || resolved=""
        fi
        if [[ -z "$resolved" ]]; then
            if [[ "$raw_dir" == /* ]]; then
                resolved="${raw_dir%/}"
            else
                resolved="$(pwd)/${raw_dir%/}"
            fi
        fi
        dest_dir="${resolved:-/}"
    fi

    case "$dest_dir" in
        "$source_abs"|"$source_abs"/*)
            write_log "Destination must not be inside the source path: $dest_dir" ERROR
            return 1
            ;;
    esac

    local timestamp
    timestamp=$(date +%Y%m%d_%H%M%S)
    local auto_name=0
    if [[ -z "$target" ]]; then
        auto_name=1
        target="${dest_dir}/backup_${timestamp}.zip"
        # Avoid colliding with a backup created in the same second
        local suffix=1
        while [[ -e "$target" ]]; do
            target="${dest_dir}/backup_${timestamp}_${suffix}.zip"
            suffix=$((suffix + 1))
        done
    fi

    local target_exists=0
    [[ -e "$target" ]] && target_exists=1

    if (( PB_DRY_RUN == 1 )); then
        write_log "Dry run: would create backup $target from $source_abs" INFO
        if (( target_exists == 1 && auto_name == 0 )); then
            write_log "Dry run: $target already exists and would require --yes to overwrite" WARNING
        fi
        if (( PB_JSON == 1 )); then
            local exists_json="false"
            (( target_exists == 1 )) && exists_json="true"
            emit_json "$(printf '{"dry_run":true,"source":"%s","destination":"%s","exists":%s}' \
                "$(json_escape "$source_abs")" "$(json_escape "$target")" "$exists_json")"
        fi
        return 0
    fi

    if (( target_exists == 1 && PB_YES != 1 )); then
        write_log "Backup already exists: $target (use --yes to overwrite)" ERROR
        return 1
    fi

    if [[ ! -d "$dest_dir" ]]; then
        if ! mkdir -p -- "$dest_dir" 2>/dev/null; then
            write_log "Could not create backup directory: $dest_dir" ERROR
            return 1
        fi
    fi

    local tmp="${target}.tmp.$$"
    rm -f -- "$tmp" 2>/dev/null || true

    if command_exists zip; then
        local -a zip_args=(-r -q "$tmp" "$source_base")
        local ex=""
        for ex in "${PB_EXCLUDES[@]}"; do
            [[ -n "$ex" ]] && zip_args+=(-x "$ex")
        done
        if ! ( cd "$source_parent" && zip "${zip_args[@]}" ) >/dev/null 2>&1; then
            rm -f -- "$tmp" 2>/dev/null || true
            write_log "Failed to create backup archive" ERROR
            return 1
        fi
    elif [[ -n "$(find_python)" ]]; then
        if ! create_zip_python "$tmp" "$source_parent" "$source_base" "${PB_EXCLUDES[@]}"; then
            rm -f -- "$tmp" 2>/dev/null || true
            write_log "Failed to create backup archive" ERROR
            return 1
        fi
    else
        write_log "No archive tool available. Please install zip: sudo apt-get install zip" ERROR
        return 1
    fi

    if [[ ! -s "$tmp" ]]; then
        rm -f -- "$tmp" 2>/dev/null || true
        write_log "Failed to create backup archive (empty output)" ERROR
        return 1
    fi

    if ! mv -f -- "$tmp" "$target" 2>/dev/null; then
        rm -f -- "$tmp" 2>/dev/null || true
        write_log "Failed to move archive into place: $target" ERROR
        return 1
    fi

    local hash=""
    local checksum_file="${target}.sha256"
    if hash=$(file_sha256 "$target"); then
        if ! printf '%s  %s\n' "$hash" "$(basename "$target")" > "$checksum_file" 2>/dev/null; then
            write_log "Warning: could not write checksum file" WARNING
            checksum_file=""
        fi
    else
        write_log "Warning: could not calculate SHA256 checksum for backup" WARNING
        checksum_file=""
    fi

    local size_bytes=""
    size_bytes=$(wc -c < "$target" 2>/dev/null | tr -d '[:space:]')
    [[ "$size_bytes" =~ ^[0-9]+$ ]] || size_bytes=0

    prune_old_backups "$dest_dir" "$PB_KEEP" "$target"

    if (( PB_JSON == 1 )); then
        emit_json "$(printf '{"source":"%s","destination":"%s","size_bytes":%s,"sha256":"%s","checksum_file":"%s"}' \
            "$(json_escape "$source_abs")" "$(json_escape "$target")" "$size_bytes" "${hash:-}" "$(json_escape "$checksum_file")")"
    else
        write_log "Backup created successfully: $target" SUCCESS
        if [[ -n "$checksum_file" ]]; then
            write_log "Checksum saved: $checksum_file" SUCCESS
        fi
        write_log "Backup size: ${size_bytes} bytes" INFO
    fi
    return 0
}

# ---------------------------------------------------------------------------
# Network operations
# ---------------------------------------------------------------------------

record_network_line() {
    local name="$1"
    local rx="$2"
    local tx="$3"
    [[ -z "$name" || "$name" == "lo" ]] && return 0
    [[ "$rx" =~ ^[0-9]+$ && "$tx" =~ ^[0-9]+$ ]] || return 0
    local rx_mb="" tx_mb=""
    rx_mb=$(awk -v b="$rx" 'BEGIN { printf "%.2f", b / 1048576 }')
    tx_mb=$(awk -v b="$tx" 'BEGIN { printf "%.2f", b / 1048576 }')
    PB_NET_FOUND=1
    if (( PB_JSON == 1 )); then
        [[ -n "$PB_NET_JSON_ITEMS" ]] && PB_NET_JSON_ITEMS+=","
        PB_NET_JSON_ITEMS+=$(printf '{"interface":"%s","rx_bytes":%s,"tx_bytes":%s,"rx_mb":%s,"tx_mb":%s}' \
            "$(json_escape "$name")" "$rx" "$tx" "$rx_mb" "$tx_mb")
    else
        write_log "Interface: $name - RX: ${rx_mb} MB, TX: ${tx_mb} MB" SUCCESS
    fi
}

get_network_stats() {
    write_log "Fetching network statistics..." INFO
    PB_NET_FOUND=0
    PB_NET_JSON_ITEMS=""

    local netdev="${PROC_ROOT}/net/dev"
    local name="" rx="" tx=""

    if [[ -r "$netdev" ]]; then
        while read -r name rx tx; do
            record_network_line "$name" "$rx" "$tx"
        done < <(awk 'NR > 2 { gsub(/^[ \t]+/, ""); split($0, a, ":"); n = split(a[2], f); if (n >= 9) printf "%s %s %s\n", a[1], f[1], f[9] }' "$netdev" 2>/dev/null)
    fi

    if (( PB_NET_FOUND == 0 )) && command_exists ip; then
        while read -r name rx tx; do
            record_network_line "$name" "$rx" "$tx"
        done < <(ip -s -o link show 2>/dev/null | awk '{
            name = $2; sub(/:$/, "", name); rx = 0; tx = 0;
            for (i = 1; i <= NF; i++) {
                if ($i == "RX:") rx = $(i + 1);
                if ($i == "TX:") tx = $(i + 1);
            }
            printf "%s %s %s\n", name, rx, tx;
        }')
    fi

    if (( PB_NET_FOUND == 0 )) && command_exists ifconfig; then
        write_log "Network Configuration:" SUCCESS
        ifconfig 2>/dev/null | grep -E "^[a-z]|inet " | head -20
        return 0
    fi

    if (( PB_NET_FOUND == 0 )); then
        write_log "No network statistics source available (checked ${netdev}, ip, ifconfig)" ERROR
        return 1
    fi

    if (( PB_JSON == 1 )); then
        emit_json "[${PB_NET_JSON_ITEMS}]"
    fi
    return 0
}

get_ip_info() {
    local ip_address="${1:-}"

    if [[ -z "$ip_address" ]]; then
        write_log "IP address cannot be empty" ERROR
        return 1
    fi
    if ! validate_ip "$ip_address"; then
        write_log "Invalid IP address: $ip_address" ERROR
        return 1
    fi
    if ! command_exists curl; then
        write_log "curl command not found. Please install: sudo apt-get install curl" ERROR
        return 1
    fi

    write_log "Looking up IP information for $ip_address..." INFO

    local url="https://ipwho.is/${ip_address}?fields=success,message,ip,type,country,region,city,latitude,longitude,connection.isp,connection.org"
    local response=""
    if ! response=$(curl -fsS --max-time 10 "$url" 2>/dev/null) || [[ -z "$response" ]]; then
        write_log "Failed to retrieve location for IP: $ip_address" ERROR
        return 1
    fi

    local status=""
    status=$(json_extract "$response" "success")
    if [[ "$status" != "true" ]]; then
        local msg=""
        msg=$(json_extract "$response" "message")
        if [[ -n "$msg" ]]; then
            write_log "Failed to retrieve location for IP ${ip_address}: $msg" ERROR
        else
            write_log "Failed to retrieve location for IP: $ip_address" ERROR
        fi
        return 1
    fi

    local ip="" type="" country="" city="" region="" isp="" org="" lat="" lon=""
    ip=$(json_extract "$response" "ip")
    type=$(json_extract "$response" "type")
    country=$(json_extract "$response" "country")
    city=$(json_extract "$response" "city")
    region=$(json_extract "$response" "region")
    isp=$(json_extract "$response" "connection.isp")
    org=$(json_extract "$response" "connection.org")
    lat=$(json_extract "$response" "latitude")
    lon=$(json_extract "$response" "longitude")

    if (( PB_JSON == 1 )); then
        local lat_json="${lat:-null}"
        local lon_json="${lon:-null}"
        emit_json "$(printf '{"ip":"%s","status":"success","type":"%s","country":"%s","region":"%s","city":"%s","isp":"%s","org":"%s","lat":%s,"lon":%s}' \
            "$(json_escape "$ip")" "$(json_escape "$type")" "$(json_escape "$country")" "$(json_escape "$region")" \
            "$(json_escape "$city")" "$(json_escape "$isp")" "$(json_escape "$org")" "$lat_json" "$lon_json")"
    else
        write_log "IP: $ip" SUCCESS
        write_log "Status: $status" SUCCESS
        write_log "Location: $city, $region, $country" SUCCESS
        write_log "ISP: $isp" SUCCESS
        write_log "Organisation: $org" SUCCESS
        write_log "Longitude and Latitude: $lon, $lat" SUCCESS
    fi
    return 0
}

# ---------------------------------------------------------------------------
# PDF protection (qpdf)
# ---------------------------------------------------------------------------

protect_pdf() {
    local file_path="${1:-}"
    local password="$PB_PDF_PASSWORD"

    if [[ -z "$file_path" ]]; then
        write_log "PDF file path cannot be empty" ERROR
        return 1
    fi
    if [[ ! -f "$file_path" ]]; then
        write_log "PDF file not found: $file_path" ERROR
        return 1
    fi
    if [[ "${file_path,,}" != *.pdf ]]; then
        write_log "File must have a .pdf extension: $file_path" ERROR
        return 1
    fi
    if ! command_exists qpdf; then
        write_log "qpdf command not found. Install qpdf to protect PDFs (e.g. sudo apt-get install qpdf)" ERROR
        return 1
    fi

    if [[ -z "$password" && "$PB_PASSWORD_STDIN" -eq 1 ]]; then
        IFS= read -r password || password=""
    fi

    if [[ -z "$password" ]]; then
        local confirm=""
        if ! prompt_secret password "Enter password for PDF: "; then
            eof_exit_message
            return 1
        fi
        if ! prompt_secret confirm "Confirm password: "; then
            eof_exit_message
            return 1
        fi
        if [[ "$password" != "$confirm" ]]; then
            write_log "Passwords do not match" ERROR
            return 1
        fi
    fi

    if [[ -z "$password" ]]; then
        write_log "Password cannot be empty" ERROR
        return 1
    fi

    local output="${file_path%????}_protected.pdf"
    if [[ -e "$output" && "$PB_YES" -ne 1 ]]; then
        local overwrite=""
        if ! prompt_input overwrite "Output already exists: $output. Overwrite? [y/N]: "; then
            eof_exit_message
            return 1
        fi
        if [[ ! "$overwrite" =~ ^[Yy]([Ee][Ss])?$ ]]; then
            write_log "Cancelled." INFO
            return 1
        fi
    fi

    write_log "Note: qpdf receives the password as a command-line argument; it may be visible in the process list." WARNING

    local exit_code=0
    qpdf --encrypt "$password" "$password" 256 -- "$file_path" "$output" 2>/dev/null || exit_code=$?
    if (( exit_code == 0 )) && [[ -s "$output" ]]; then
        if (( PB_JSON == 1 )); then
            emit_json "$(printf '{"input":"%s","output":"%s","status":"protected"}' \
                "$(json_escape "$file_path")" "$(json_escape "$output")")"
        else
            write_log "PDF protected successfully: $output" SUCCESS
        fi
        return 0
    fi
    write_log "Failed to protect PDF (qpdf exit code ${exit_code})" ERROR
    return 1
}

# ---------------------------------------------------------------------------
# Menu
# ---------------------------------------------------------------------------

show_menu() {
    if [[ -t 1 ]]; then
        clear 2>/dev/null || true
    fi
    printf '%b=== System Utility Script ===%b\n' "$CYAN" "$NC"
    printf '1. Kill Process\n'
    printf '2. System Health Check\n'
    printf '3. Free Space Monitoring\n'
    printf '4. PDF Password Protection\n'
    printf '5. Retrieve File Hash\n'
    printf '6. IP Location Lookup\n'
    printf '7. Get Network Stats\n'
    printf '8. Backup Files\n'
    printf '9. Exit\n'
    printf '%b=========%b\n\n' "$CYAN" "$NC"
}

interactive_menu() {
    init_runtime
    write_log "PowerBash Utility Script started on Linux" SUCCESS

    local choice="" process_name="" mount_point="" file_path="" ip_address="" source_path="" backup_path="" confirm=""

    while true; do
        show_menu
        if ! prompt_input choice "Enter your choice (1-9): "; then
            eof_exit_message
            return 0
        fi

        case "$choice" in
            1)
                prompt_input process_name "Enter exact process name to kill: " || { eof_exit_message; return 0; }
                kill_process "$process_name"
                ;;
            2)
                get_system_health
                ;;
            3)
                prompt_input mount_point "Enter mount point to check (default: /): " || { eof_exit_message; return 0; }
                mount_point="${mount_point:-/}"
                get_free_space "$mount_point"
                ;;
            4)
                prompt_input file_path "Enter full path to PDF file: " || { eof_exit_message; return 0; }
                protect_pdf "$file_path"
                ;;
            5)
                prompt_input file_path "Enter file path for hash calculation: " || { eof_exit_message; return 0; }
                get_file_hash "$file_path"
                ;;
            6)
                prompt_input ip_address "Enter IP address for location lookup: " || { eof_exit_message; return 0; }
                get_ip_info "$ip_address"
                ;;
            7)
                get_network_stats
                ;;
            8)
                prompt_input source_path "Enter source path to backup: " || { eof_exit_message; return 0; }
                prompt_input backup_path "Enter destination directory or .zip file (default: ~/Backups/backup_<timestamp>.zip): " || { eof_exit_message; return 0; }
                backup_files "$source_path" "$backup_path"
                ;;
            9)
                write_log "Exiting script..." INFO
                printf '%bGoodbye!%b\n' "$CYAN" "$NC"
                return 0
                ;;
            *)
                write_log "Invalid choice. Please select 1-9." ERROR
                ;;
        esac

        if [[ -t 0 ]]; then
            printf '\n'
            prompt_input confirm "Press Enter to continue..." || { eof_exit_message; return 0; }
        fi
    done
}

# ---------------------------------------------------------------------------
# Command line interface
# ---------------------------------------------------------------------------

usage() {
    cat <<'EOF'
PowerBash - cross-platform system utility scripts

Usage:
  script.sh [options]                      Start the interactive menu
  script.sh [options] <command> [args]

Commands:
  kill <name> [--yes]                      Terminate processes by exact name (SIGTERM, then SIGKILL)
  health                                   Show CPU, memory, swap, load average and uptime
  disk [mount|--all]                       Show free space for a mount point (default: /) or all filesystems
  hash <file> [--algorithm ALGO] [--check HASH]
                                           Calculate a file hash (sha256, sha1, md5, sha512) and optionally verify it
  ip <address>                             Look up geolocation via https://ipwho.is (IPv4/IPv6)
  net                                      Show network interface RX/TX statistics
  backup <source> [destination] [--exclude PATTERN]... [--keep N]
                                           Create a timestamped ZIP backup with a .sha256 checksum file
  pdf <file> [--password-stdin]            Encrypt a PDF with qpdf (AES-256)
  help                                     Show this help

Options:
  --json          Emit machine-readable JSON on stdout (logs go to stderr)
  --yes, -y       Assume yes (skip confirmation prompts / allow overwrite)
  --dry-run, -n   Show what a backup would do without writing anything
  --no-color      Disable colored output
  --version, -V   Show version
  --help, -h      Show this help

Environment variables:
  POWERBASH_LOG_DIR            Log directory (default: <script dir>/Logs)
  POWERBASH_LOG_RETENTION_DAYS Delete POWERBASH_*.log older than N days (default: 30)
  POWERBASH_BACKUP_DIR         Default backup directory (default: ~/Backups)
  POWERBASH_THRESHOLD_GB       Free space warning threshold in GB (default: 30)
  POWERBASH_SAMPLE_INTERVAL    CPU sampling interval in seconds for 'health' (default: 1)
  POWERBASH_PDF_PASSWORD       Password for 'pdf' (prefer --password-stdin or prompt)

Exit codes:
  0 success, 1 error, 2 usage error, 3 hash mismatch
EOF
}

invoke_cli() {
    local -a positional=()
    while (( $# > 0 )); do
        case "$1" in
            --json) PB_JSON=1 ;;
            --yes|-y) PB_YES=1 ;;
            --dry-run|-n) PB_DRY_RUN=1 ;;
            --all|-a) PB_ALL=1 ;;
            --no-color)
                RED=''; GREEN=''; YELLOW=''; CYAN=''; NC=''
                NO_COLOR=1
                ;;
            --algorithm|--algo)
                if (( $# < 2 )); then
                    write_log "--algorithm requires a value" ERROR
                    return 2
                fi
                PB_ALGO="$2"
                shift
                ;;
            --check)
                if (( $# < 2 )); then
                    write_log "--check requires a hash value" ERROR
                    return 2
                fi
                PB_CHECK="$2"
                shift
                ;;
            --keep)
                if (( $# < 2 )) || [[ ! "$2" =~ ^[0-9]+$ ]]; then
                    write_log "--keep requires a non-negative integer" ERROR
                    return 2
                fi
                PB_KEEP="$2"
                shift
                ;;
            --exclude)
                if (( $# < 2 )); then
                    write_log "--exclude requires a pattern" ERROR
                    return 2
                fi
                PB_EXCLUDES+=("$2")
                shift
                ;;
            --interval)
                if (( $# < 2 )) || [[ ! "$2" =~ ^[0-9]*[.]?[0-9]+$ ]]; then
                    write_log "--interval requires a number" ERROR
                    return 2
                fi
                SAMPLE_INTERVAL="$2"
                shift
                ;;
            --password-stdin) PB_PASSWORD_STDIN=1 ;;
            --help|-h)
                usage
                return 0
                ;;
            --version|-V)
                printf 'PowerBash %s\n' "$PB_VERSION"
                return 0
                ;;
            --)
                shift
                while (( $# > 0 )); do
                    positional+=("$1")
                    shift
                done
                break
                ;;
            -*)
                write_log "Unknown option: $1" ERROR
                usage >&2
                return 2
                ;;
            *)
                positional+=("$1")
                ;;
        esac
        shift
    done

    local command="${positional[0]:-}"
    if [[ -z "$command" ]]; then
        write_log "No command specified" ERROR
        usage >&2
        return 2
    fi

    init_runtime

    local rc=0
    case "$command" in
        kill)
            kill_process "${positional[1]:-}" || rc=$?
            ;;
        health)
            get_system_health || rc=$?
            ;;
        disk)
            if (( PB_ALL == 1 )); then
                get_all_disks || rc=$?
            else
                get_free_space "${positional[1]:-/}" || rc=$?
            fi
            ;;
        hash)
            get_file_hash "${positional[1]:-}" "${PB_ALGO:-sha256}" "${PB_CHECK:-}" || rc=$?
            ;;
        ip)
            get_ip_info "${positional[1]:-}" || rc=$?
            ;;
        net)
            get_network_stats || rc=$?
            ;;
        backup)
            backup_files "${positional[1]:-}" "${positional[2]:-}" || rc=$?
            ;;
        pdf)
            protect_pdf "${positional[1]:-}" || rc=$?
            ;;
        help)
            usage
            ;;
        *)
            write_log "Unknown command: $command" ERROR
            usage >&2
            rc=2
            ;;
    esac
    return "$rc"
}

main() {
    if (( $# > 0 )); then
        invoke_cli "$@"
        return $?
    fi
    interactive_menu
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    main "$@"
    exit $?
fi
