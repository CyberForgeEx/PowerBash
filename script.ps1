#Requires -Version 5.1
<#
.SYNOPSIS
    PowerBash - cross-platform system utility scripts (Windows / PowerShell).

.DESCRIPTION
    System administration utilities for Windows: process management, health
    monitoring, disk space, PDF password protection, file hashing, IP lookup,
    network statistics and backups. Runs as an interactive menu or as a
    non-interactive CLI with JSON output for automation.
#>

[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Destructive operations ask for confirmation unless -Force/--yes is passed.')]
param()

$script:Version = '1.1.0'

# ---------------------------------------------------------------------------
# Runtime configuration (env vars can override)
# ---------------------------------------------------------------------------

$script:LogDir = $null
$script:LogFile = $null
$script:BackupDir = $null
$script:ThresholdGB = 30
$script:LogRetentionDays = 30
$script:SampleInterval = 1
$script:NoColor = $false
$script:JsonMode = $false
$script:AssumeYes = $false
$script:DryRun = $false
$script:AllDrives = $false
$script:KeepBackups = 0
$script:PasswordStdin = $false
$script:InvocationName = $MyInvocation.InvocationName

# ---------------------------------------------------------------------------
# Output helpers
# ---------------------------------------------------------------------------

function Write-Ui {
    param (
        [string]$Text = '',
        [ConsoleColor]$Color = [ConsoleColor]::Gray
    )
    if ($script:NoColor -or [Console]::IsOutputRedirected) {
        [Console]::Out.WriteLine($Text)
        return
    }
    $previous = [Console]::ForegroundColor
    try {
        [Console]::ForegroundColor = $Color
        [Console]::Out.WriteLine($Text)
    } finally {
        [Console]::ForegroundColor = $previous
    }
}

function Get-PBLogFile {
    if ($script:LogFile) {
        return $script:LogFile
    }
    if (-not $script:LogDir) {
        $script:LogDir = Join-Path $PSScriptRoot 'Logs'
    }
    try {
        if (-not (Test-Path -LiteralPath $script:LogDir)) {
            New-Item -ItemType Directory -Path $script:LogDir -Force -ErrorAction Stop | Out-Null
        }
        $script:LogFile = Join-Path $script:LogDir ("POWERBASH_{0}.log" -f (Get-Date -Format 'yyyyMMdd'))
        return $script:LogFile
    } catch {
        return $null
    }
}

function Remove-OldPBLog {
    if (-not $script:LogDir -or -not (Test-Path -LiteralPath $script:LogDir)) {
        return
    }
    $days = 0
    if (-not [int]::TryParse([string]$script:LogRetentionDays, [ref]$days) -or $days -le 0) {
        return
    }
    $cutoff = (Get-Date).AddDays(-$days)
    try {
        Get-ChildItem -LiteralPath $script:LogDir -Filter 'POWERBASH_*.log' -File -ErrorAction SilentlyContinue |
            Where-Object { $_.LastWriteTime -lt $cutoff } |
            Remove-Item -Force -ErrorAction SilentlyContinue
    } catch {
        # Pruning is best effort
        $null = $_
    }
}

function Write-PBLog {
    param (
        [string]$Message,
        [string]$LogLevel = 'INFO'
    )
    $timestamp = Get-Date -Format 'yyyy-MM-dd HH:mm:ss'
    $logMessage = "[$timestamp] [$LogLevel] $Message"

    $logFile = Get-PBLogFile
    if ($logFile) {
        try {
            Add-Content -LiteralPath $logFile -Value $logMessage -Encoding UTF8 -ErrorAction Stop
        } catch {
            # Logging must never break the command
            $null = $_
        }
    }

    if ($script:JsonMode) {
        [Console]::Error.WriteLine($logMessage)
        return
    }

    $color = [ConsoleColor]::Gray
    switch ($LogLevel) {
        'ERROR'   { $color = [ConsoleColor]::Red }
        'WARNING' { $color = [ConsoleColor]::Yellow }
        'SUCCESS' { $color = [ConsoleColor]::Green }
        'INFO'    { $color = [ConsoleColor]::Cyan }
    }
    Write-Ui -Text $logMessage -Color $color
}

function Write-PBJson {
    param (
        [Parameter(Mandatory = $true)]
        $Data
    )
    $json = ConvertTo-Json -InputObject $Data -Compress -Depth 6
    [Console]::Out.WriteLine($json)
}

# ---------------------------------------------------------------------------
# Runtime initialization and input helpers
# ---------------------------------------------------------------------------

function Initialize-Runtime {
    $envLogDir = $env:POWERBASH_LOG_DIR
    if ($envLogDir) {
        $script:LogDir = $envLogDir
    } elseif (-not $script:LogDir) {
        $script:LogDir = Join-Path $PSScriptRoot 'Logs'
    }
    $script:LogFile = $null

    $envBackupDir = $env:POWERBASH_BACKUP_DIR
    if ($envBackupDir) {
        $script:BackupDir = $envBackupDir
    } elseif (-not $script:BackupDir) {
        $script:BackupDir = Join-Path $env:USERPROFILE 'Backups'
    }

    $parsed = 0
    if ([int]::TryParse([string]$env:POWERBASH_THRESHOLD_GB, [ref]$parsed) -and $parsed -ge 0) {
        $script:ThresholdGB = $parsed
    }
    if ([int]::TryParse([string]$env:POWERBASH_LOG_RETENTION_DAYS, [ref]$parsed) -and $parsed -ge 0) {
        $script:LogRetentionDays = $parsed
    }
    $interval = 0.0
    if ([double]::TryParse([string]$env:POWERBASH_SAMPLE_INTERVAL, [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$interval) -and $interval -gt 0) {
        $script:SampleInterval = $interval
    }
    if (-not $script:SampleInterval -or $script:SampleInterval -le 0) {
        $script:SampleInterval = 1
    }

    $script:JsonMode = [bool]$script:JsonMode
    $script:NoColor = [bool]$script:NoColor

    Remove-OldPBLog
}

function Read-PBInput {
    param ([string]$PromptText = '')
    if ($PromptText) {
        return (Read-Host -Prompt $PromptText)
    }
    return (Read-Host)
}

function Invoke-EOFMessaging {
    Write-PBLog -Message 'Input closed. Exiting.' -LogLevel 'INFO'
}

# ---------------------------------------------------------------------------
# Validation helpers
# ---------------------------------------------------------------------------

function Test-IPAddress {
    param ([string]$Address)
    if ([string]::IsNullOrWhiteSpace($Address) -or $Address.Length -gt 45) {
        return $false
    }
    if ($Address -notmatch '^[0-9A-Fa-f:.]+$') {
        return $false
    }

    if ($Address -match '^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$') {
        foreach ($octet in $Matches[1..4]) {
            $value = 0
            if (-not [int]::TryParse($octet, [ref]$value) -or $value -gt 255) {
                return $false
            }
        }
        return $true
    }

    if ($Address -match ':') {
        if ($Address -match ':::') {
            return $false
        }
        if (($Address.ToCharArray() | Where-Object { $_ -eq ':' }).Count -gt 7) {
            return $false
        }
        if ([regex]::Matches($Address, '::').Count -gt 1) {
            return $false
        }
        $groups = $Address.Split(':')
        $nonEmpty = 0
        foreach ($group in $groups) {
            if ($group -eq '') {
                continue
            }
            $nonEmpty++
            if ($group -notmatch '^[0-9A-Fa-f]{1,4}$') {
                return $false
            }
        }
        if ($Address -notmatch '::' -and $nonEmpty -ne 8) {
            return $false
        }
        $parsedIp = $null
        if (-not [System.Net.IPAddress]::TryParse($Address, [ref]$parsedIp)) {
            return $false
        }
        return $true
    }

    return $false
}

function Test-Admin {
    try {
        $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
        $principal = New-Object Security.Principal.WindowsPrincipal($identity)
        return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    } catch {
        return $false
    }
}

function ConvertFrom-SecureValue {
    param ([System.Security.SecureString]$SecureValue)
    if ($null -eq $SecureValue) {
        return ''
    }
    $bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($SecureValue)
    try {
        return [Runtime.InteropServices.Marshal]::PtrToStringAuto($bstr)
    } finally {
        [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr)
    }
}

function ConvertTo-Secret {
    param ([string]$Text)
    $secure = New-Object System.Security.SecureString
    if ($Text) {
        foreach ($ch in $Text.ToCharArray()) {
            $secure.AppendChar($ch)
        }
    }
    $secure.MakeReadOnly()
    return $secure
}

# ---------------------------------------------------------------------------
# Process management
# ---------------------------------------------------------------------------

function Get-ParentProcessId {
    try {
        $proc = Get-CimInstance -ClassName Win32_Process -Filter "ProcessId=$PID" -ErrorAction Stop
        if ($proc) {
            return [int]$proc.ParentProcessId
        }
    } catch {
        # Best effort
        $null = $_
    }
    return -1
}

function Stop-ProcessByName {
    param (
        [string]$ProcessName,
        [switch]$Force
    )
    if ([string]::IsNullOrWhiteSpace($ProcessName)) {
        Write-PBLog -Message 'Process name cannot be empty' -LogLevel 'ERROR'
        return 1
    }
    if ($ProcessName -match '[\\/]' -or $ProcessName.Length -gt 128) {
        Write-PBLog -Message "Invalid process name: $ProcessName" -LogLevel 'ERROR'
        return 1
    }

    $cleanName = $ProcessName
    if ($cleanName -match '(?i)\.exe$') {
        $cleanName = $cleanName.Substring(0, $cleanName.Length - 4)
    }

    $processes = @()
    try {
        $processes = @(Get-Process -Name $cleanName -ErrorAction Stop)
    } catch {
        $processes = @()
    }
    if ($processes.Count -eq 0) {
        Write-PBLog -Message "No process found with exact name: $ProcessName" -LogLevel 'ERROR'
        return 1
    }

    $parentId = Get-ParentProcessId
    $targets = @()
    foreach ($proc in $processes) {
        if ($proc.Id -eq $PID -or $proc.Id -eq $parentId) {
            continue
        }
        $targets += $proc
    }

    if ($targets.Count -eq 0) {
        Write-PBLog -Message "No process found with exact name: $ProcessName (own process and parent excluded)" -LogLevel 'ERROR'
        return 1
    }

    foreach ($proc in $targets) {
        Write-PBLog -Message "Found process: $($proc.ProcessName) (PID: $($proc.Id))" -LogLevel 'INFO'
    }

    if (-not ($Force -or $script:AssumeYes)) {
        $answer = Read-PBInput ("Terminate {0} process(es) named '{1}'? [y/N]: " -f $targets.Count, $cleanName)
        if ($null -eq $answer) {
            Invoke-EOFMessaging
            return 1
        }
        if ($answer -notmatch '^(?i)y(es)?$') {
            Write-PBLog -Message 'Cancelled.' -LogLevel 'INFO'
            return 1
        }
    }

    $failed = 0
    foreach ($proc in $targets) {
        $procId = $proc.Id
        $procLabel = $proc.ProcessName
        try {
            Stop-Process -Id $procId -Force -ErrorAction Stop
            Write-PBLog -Message "Terminated process: $procLabel (PID: $procId)" -LogLevel 'SUCCESS'
        } catch {
            $message = $_.Exception.Message
            Write-PBLog -Message "Could not terminate process: $procLabel (PID: $procId): $message" -LogLevel 'ERROR'
            $failed = 1
        }
    }
    return $failed
}

# ---------------------------------------------------------------------------
# System monitoring
# ---------------------------------------------------------------------------

function Get-CpuPercent {
    $intervalMs = [int]([math]::Max(0.05, $script:SampleInterval) * 1000)
    try {
        $first = Get-CimInstance -ClassName Win32_PerfRawData_PerfOS_Processor -Filter "Name='_Total'" -ErrorAction Stop
        Start-Sleep -Milliseconds $intervalMs
        $second = Get-CimInstance -ClassName Win32_PerfRawData_PerfOS_Processor -Filter "Name='_Total'" -ErrorAction Stop
        $dt = [double]$second.Timestamp_Sys100NS - [double]$first.Timestamp_Sys100NS
        $dp = [double]$second.PercentProcessorTime - [double]$first.PercentProcessorTime
        if ($dt -gt 0) {
            return [math]::Round((1 - ($dp / $dt)) * 100, 1)
        }
        return [double]0
    } catch {
        try {
            $cpu = Get-CimInstance -ClassName Win32_Processor -ErrorAction Stop | Select-Object -ExpandProperty LoadPercentage -First 1
            if ($null -ne $cpu) {
                return [math]::Round([double]$cpu, 1)
            }
        } catch {
            # fall through
            $null = $_
        }
        return $null
    }
}

function Get-SystemHealth {
    Write-PBLog -Message 'Fetching system health information...' -LogLevel 'INFO'
    $cpu = Get-CpuPercent
    if ($null -eq $cpu) {
        Write-PBLog -Message 'Unable to read CPU statistics' -LogLevel 'ERROR'
        return 1
    }

    try {
        $os = Get-CimInstance -ClassName Win32_OperatingSystem -ErrorAction Stop
    } catch {
        Write-PBLog -Message "Unable to read memory statistics: $($_.Exception.Message)" -LogLevel 'ERROR'
        return 1
    }

    $totalKb = [double]$os.TotalVisibleMemorySize
    $freeKb = [double]$os.FreePhysicalMemory
    if ($totalKb -le 0) {
        Write-PBLog -Message 'Unable to read memory statistics' -LogLevel 'ERROR'
        return 1
    }
    $usedKb = $totalKb - $freeKb
    $memPercent = [math]::Round(($usedKb / $totalKb) * 100, 2)
    $memTotalGb = [math]::Round($totalKb / 1MB, 2)
    $memUsedGb = [math]::Round($usedKb / 1MB, 2)

    $swapTotalGb = 0.0
    $swapUsedGb = 0.0
    try {
        $pageFiles = @(Get-CimInstance -ClassName Win32_PageFileUsage -ErrorAction Stop)
        foreach ($pf in $pageFiles) {
            $swapTotalGb += [double]$pf.AllocatedBaseSize / 1024.0
            $swapUsedGb += [double]$pf.CurrentUsage / 1024.0
        }
        $swapTotalGb = [math]::Round($swapTotalGb, 2)
        $swapUsedGb = [math]::Round($swapUsedGb, 2)
    } catch {
        $swapTotalGb = 0.0
        $swapUsedGb = 0.0
    }

    $uptimeSeconds = 0.0
    try {
        if ($os.LastBootUpTime) {
            $uptimeSeconds = ((Get-Date) - $os.LastBootUpTime).TotalSeconds
        }
    } catch {
        $uptimeSeconds = 0.0
    }
    if ($uptimeSeconds -lt 0) {
        $uptimeSeconds = 0.0
    }

    if ($script:JsonMode) {
        Write-PBJson -Data ([ordered]@{
            cpu_percent    = [double]$cpu
            memory_percent = [double]$memPercent
            memory_used_gb = [double]$memUsedGb
            memory_total_gb = [double]$memTotalGb
            swap_used_gb   = [double]$swapUsedGb
            swap_total_gb  = [double]$swapTotalGb
            uptime_seconds = [int]$uptimeSeconds
        })
    } else {
        Write-PBLog -Message ("CPU Usage: {0}%" -f $cpu) -LogLevel 'SUCCESS'
        Write-PBLog -Message ("Memory Usage: {0}% ({1} GB used of {2} GB)" -f $memPercent, $memUsedGb, $memTotalGb) -LogLevel 'SUCCESS'
        if ($swapTotalGb -gt 0) {
            Write-PBLog -Message ("Swap Usage: {0} GB used of {1} GB" -f $swapUsedGb, $swapTotalGb) -LogLevel 'SUCCESS'
        } else {
            Write-PBLog -Message 'Swap: not configured' -LogLevel 'INFO'
        }
        $days = [int][math]::Floor($uptimeSeconds / 86400)
        $hours = [int][math]::Floor(($uptimeSeconds % 86400) / 3600)
        $minutes = [int][math]::Floor(($uptimeSeconds % 3600) / 60)
        Write-PBLog -Message ("Uptime: {0}d {1}h {2}m" -f $days, $hours, $minutes) -LogLevel 'SUCCESS'
    }
    return 0
}

function ConvertTo-DriveLetter {
    param ([string]$Drive)
    if ([string]::IsNullOrWhiteSpace($Drive)) {
        return 'C:'
    }
    $trimmed = $Drive.Trim()
    if ($trimmed -match '^[A-Za-z]$') {
        $trimmed = $trimmed + ':'
    }
    if ($trimmed -notmatch '^[A-Za-z]:$') {
        return $null
    }
    return $trimmed.ToUpperInvariant()
}

function Get-FreeSpace {
    param ([string]$DriveLetter = 'C:')
    $drive = ConvertTo-DriveLetter -Drive $DriveLetter
    if (-not $drive) {
        Write-PBLog -Message "Invalid drive letter: $DriveLetter (expected e.g. C:)" -LogLevel 'ERROR'
        return 1
    }

    $safeDrive = $drive.Replace("'", "''")
    $disk = $null
    try {
        $disk = Get-CimInstance -ClassName Win32_LogicalDisk -Filter "DeviceID='$safeDrive'" -ErrorAction Stop
    } catch {
        Write-PBLog -Message "Error checking disk space: $($_.Exception.Message)" -LogLevel 'ERROR'
        return 1
    }
    if ($null -eq $disk -or $null -eq $disk.Size -or [double]$disk.Size -le 0) {
        Write-PBLog -Message "Drive not found: $drive" -LogLevel 'ERROR'
        return 1
    }

    $totalBytes = [double]$disk.Size
    $freeBytes = [double]$disk.FreeSpace
    $usedBytes = $totalBytes - $freeBytes
    $totalGb = [math]::Round($totalBytes / 1GB, 2)
    $freeGb = [math]::Round($freeBytes / 1GB, 2)
    $usedPct = [math]::Round(($usedBytes / $totalBytes) * 100, 1)
    $freePct = [math]::Round(($freeBytes / $totalBytes) * 100, 1)
    $warning = ($freeGb -lt $script:ThresholdGB)

    if ($script:JsonMode) {
        Write-PBJson -Data ([ordered]@{
            mount        = $drive
            total_gb     = [double]$totalGb
            free_gb      = [double]$freeGb
            used_percent = [double]$usedPct
            free_percent = [double]$freePct
            threshold_gb = [double]$script:ThresholdGB
            warning      = [bool]$warning
        })
    } else {
        Write-PBLog -Message ("Drive {0} - Free Space: {1} GB / Total: {2} GB ({3}% used, {4}% free)" -f $drive, $freeGb, $totalGb, $usedPct, $freePct) -LogLevel 'SUCCESS'
        if ($warning) {
            Write-PBLog -Message ("Warning: Free space is below {0} GB!" -f $script:ThresholdGB) -LogLevel 'WARNING'
        }
    }
    return 0
}

function Get-AllDiskSpace {
    $disks = @()
    try {
        $disks = @(Get-CimInstance -ClassName Win32_LogicalDisk -ErrorAction Stop | Where-Object { $_.Size -gt 0 })
    } catch {
        Write-PBLog -Message "Error enumerating drives: $($_.Exception.Message)" -LogLevel 'ERROR'
        return 1
    }
    if ($disks.Count -eq 0) {
        Write-PBLog -Message 'No drives found' -LogLevel 'ERROR'
        return 1
    }
    $failed = 0
    foreach ($disk in $disks) {
        $rc = Get-FreeSpace -DriveLetter $disk.DeviceID
        if ($rc -ne 0) {
            $failed = 1
        }
    }
    return $failed
}

# ---------------------------------------------------------------------------
# File operations
# ---------------------------------------------------------------------------

function Get-FileHashValue {
    param (
        [string]$FilePath,
        [string]$Algorithm = 'sha256',
        [string]$ExpectedHash = ''
    )
    if ([string]::IsNullOrWhiteSpace($FilePath)) {
        Write-PBLog -Message 'File path cannot be empty' -LogLevel 'ERROR'
        return 1
    }
    if (-not (Test-Path -LiteralPath $FilePath)) {
        Write-PBLog -Message "File not found: $FilePath" -LogLevel 'ERROR'
        return 1
    }
    if (-not (Test-Path -LiteralPath $FilePath -PathType Leaf)) {
        Write-PBLog -Message "Not a regular file: $FilePath" -LogLevel 'ERROR'
        return 1
    }

    $label = ''
    switch ($Algorithm.ToLowerInvariant()) {
        'sha256' { $label = 'SHA256' }
        'sha1'   { $label = 'SHA1' }
        'md5'    { $label = 'MD5' }
        'sha512' { $label = 'SHA512' }
        default {
            Write-PBLog -Message "Unsupported algorithm: $Algorithm (supported: sha256, sha1, md5, sha512)" -LogLevel 'ERROR'
            return 2
        }
    }

    try {
        $hash = (Get-FileHash -LiteralPath $FilePath -Algorithm $label -ErrorAction Stop).Hash.ToLowerInvariant()
    } catch {
        Write-PBLog -Message "Error calculating file hash: $($_.Exception.Message)" -LogLevel 'ERROR'
        return 1
    }

    $status = 'ok'
    if ($ExpectedHash) {
        $expected = ($ExpectedHash -replace '\s', '').ToLowerInvariant()
        if ($expected -eq $hash) {
            $status = 'match'
        } else {
            $status = 'mismatch'
        }
    }

    if ($script:JsonMode) {
        Write-PBJson -Data ([ordered]@{
            file      = $FilePath
            algorithm = $label
            hash      = $hash
            expected  = $ExpectedHash
            status    = $status
        })
    } else {
        Write-PBLog -Message "File: $FilePath" -LogLevel 'SUCCESS'
        Write-PBLog -Message "${label} Hash: $hash" -LogLevel 'SUCCESS'
        if ($status -eq 'match') {
            Write-PBLog -Message 'Hash matches expected value' -LogLevel 'SUCCESS'
        } elseif ($status -eq 'mismatch') {
            Write-PBLog -Message "Hash mismatch: expected $ExpectedHash, got $hash" -LogLevel 'ERROR'
        }
    }

    if ($status -eq 'mismatch') {
        return 3
    }
    return 0
}

# ---------------------------------------------------------------------------
# Backups
# ---------------------------------------------------------------------------

function Get-FullPathSafe {
    param ([string]$PathValue)
    try {
        return [System.IO.Path]::GetFullPath($PathValue)
    } catch {
        return $null
    }
}

function Remove-TrailingSeparator {
    param ([string]$PathValue)
    if (-not $PathValue) {
        return $PathValue
    }
    $root = [System.IO.Path]::GetPathRoot($PathValue)
    if ($PathValue -eq $root) {
        return $PathValue
    }
    return $PathValue.TrimEnd('\', '/')
}

function Test-PathInside {
    param ([string]$Child, [string]$Parent)
    if (-not $Child -or -not $Parent) {
        return $false
    }
    $childNorm = Remove-TrailingSeparator -PathValue ([System.IO.Path]::GetFullPath($Child))
    $parentNorm = Remove-TrailingSeparator -PathValue ([System.IO.Path]::GetFullPath($Parent))
    if ($childNorm.Equals($parentNorm, [System.StringComparison]::OrdinalIgnoreCase)) {
        return $true
    }
    $prefix = $parentNorm
    if (-not $prefix.EndsWith('\')) {
        $prefix = $prefix + '\'
    }
    return $childNorm.StartsWith($prefix, [System.StringComparison]::OrdinalIgnoreCase)
}

function Remove-OldPBBackup {
    param (
        [string]$Directory,
        [int]$Keep,
        [string]$Current
    )
    if ($Keep -le 0) {
        return
    }
    $files = @()
    try {
        $files = @(Get-ChildItem -LiteralPath $Directory -Filter 'backup_*.zip' -File -ErrorAction Stop |
            Sort-Object LastWriteTime -Descending)
    } catch {
        return
    }
    for ($i = $Keep; $i -lt $files.Count; $i++) {
        $old = $files[$i]
        if ($old.FullName.Equals($Current, [System.StringComparison]::OrdinalIgnoreCase)) {
            continue
        }
        try {
            Remove-Item -LiteralPath $old.FullName -Force -ErrorAction Stop
            $checksum = $old.FullName + '.sha256'
            if (Test-Path -LiteralPath $checksum) {
                Remove-Item -LiteralPath $checksum -Force -ErrorAction SilentlyContinue
            }
            Write-PBLog -Message "Removed old backup: $($old.FullName)" -LogLevel 'INFO'
        } catch {
            # Best effort
            $null = $_
        }
    }
}

function Backup-File {
    param (
        [string]$SourcePath,
        [string]$DestinationPath = '',
        [string[]]$Exclude = @(),
        [int]$Keep = 0,
        [switch]$Force
    )

    if ([string]::IsNullOrWhiteSpace($SourcePath)) {
        Write-PBLog -Message 'Source path cannot be empty' -LogLevel 'ERROR'
        return 1
    }
    if (-not (Test-Path -LiteralPath $SourcePath)) {
        Write-PBLog -Message "Source path does not exist: $SourcePath" -LogLevel 'ERROR'
        return 1
    }

    $resolved = $null
    try {
        $resolved = (Resolve-Path -LiteralPath $SourcePath -ErrorAction Stop).ProviderPath
    } catch {
        Write-PBLog -Message "Invalid source path: $SourcePath" -LogLevel 'ERROR'
        return 1
    }
    $sourceFull = Remove-TrailingSeparator -PathValue ([System.IO.Path]::GetFullPath($resolved))

    $sourceRoot = [System.IO.Path]::GetPathRoot($sourceFull)
    if ($sourceFull -eq $sourceRoot -or $sourceFull -eq $sourceRoot.TrimEnd('\')) {
        Write-PBLog -Message 'Refusing to back up the filesystem root' -LogLevel 'ERROR'
        return 1
    }

    $sourceParent = Split-Path -Parent $sourceFull
    $sourceBase = Split-Path -Leaf $sourceFull
    if (-not $sourceParent -or -not $sourceBase) {
        Write-PBLog -Message "Invalid source path: $SourcePath" -LogLevel 'ERROR'
        return 1
    }

    # Resolve destination: directory or explicit .zip file path
    $target = ''
    $destDir = ''
    if ([string]::IsNullOrWhiteSpace($DestinationPath)) {
        $destDir = if ($script:BackupDir) { $script:BackupDir } else { Join-Path $env:USERPROFILE 'Backups' }
    } elseif ((Test-Path -LiteralPath $DestinationPath -PathType Container)) {
        $destDir = $DestinationPath
    } elseif ($DestinationPath -match '(?i)\.zip$') {
        $target = $DestinationPath
        $destDir = Split-Path -Parent $target
        if (-not $destDir) {
            $destDir = (Get-Location).ProviderPath
        }
    } else {
        $destDir = $DestinationPath
    }

    $destDirFull = Get-FullPathSafe -PathValue $destDir
    if (-not $destDirFull) {
        Write-PBLog -Message "Invalid destination path: $destDir" -LogLevel 'ERROR'
        return 1
    }
    $destDirFull = Remove-TrailingSeparator -PathValue $destDirFull

    if (Test-PathInside -Child $destDirFull -Parent $sourceFull) {
        Write-PBLog -Message "Destination must not be inside the source path: $destDirFull" -LogLevel 'ERROR'
        return 1
    }

    $timestamp = Get-Date -Format 'yyyyMMdd_HHmmss'
    $autoName = $false
    if ($target) {
        $targetFull = Get-FullPathSafe -PathValue $target
        if (-not $targetFull) {
            Write-PBLog -Message "Invalid destination path: $target" -LogLevel 'ERROR'
            return 1
        }
        $target = $targetFull
        $destDirFull = Remove-TrailingSeparator -PathValue (Split-Path -Parent $target)
        if (Test-PathInside -Child $destDirFull -Parent $sourceFull) {
            Write-PBLog -Message "Destination must not be inside the source path: $destDirFull" -LogLevel 'ERROR'
            return 1
        }
    } else {
        $autoName = $true
        $target = Join-Path $destDirFull ("backup_{0}.zip" -f $timestamp)
        $suffix = 1
        while (Test-Path -LiteralPath $target) {
            $target = Join-Path $destDirFull ("backup_{0}_{1}.zip" -f $timestamp, $suffix)
            $suffix++
        }
    }

    $targetExists = Test-Path -LiteralPath $target

    if ($script:DryRun) {
        Write-PBLog -Message "Dry run: would create backup $target from $sourceFull" -LogLevel 'INFO'
        if ($targetExists -and -not $autoName) {
            Write-PBLog -Message "Dry run: $target already exists and would require --yes to overwrite" -LogLevel 'WARNING'
        }
        if ($script:JsonMode) {
            Write-PBJson -Data ([ordered]@{
                dry_run     = $true
                source      = $sourceFull
                destination = $target
                exists      = [bool]$targetExists
            })
        }
        return 0
    }

    if ($targetExists -and -not ($Force -or $script:AssumeYes)) {
        Write-PBLog -Message "Backup already exists: $target (use --yes to overwrite)" -LogLevel 'ERROR'
        return 1
    }

    if (-not (Test-Path -LiteralPath $destDirFull)) {
        try {
            New-Item -ItemType Directory -Path $destDirFull -Force -ErrorAction Stop | Out-Null
        } catch {
            Write-PBLog -Message "Could not create backup directory: $destDirFull" -LogLevel 'ERROR'
            return 1
        }
    }

    $tmp = "{0}.tmp.{1}.zip" -f ($target -replace '(?i)\.zip$', ''), $PID
    if (Test-Path -LiteralPath $tmp) {
        Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
    }

    $created = $false
    $tarCmd = Get-Command -Name 'tar.exe' -ErrorAction SilentlyContinue
    if ($tarCmd) {
        $tarArgs = @('-a', '-c', '-f', $tmp, '-C', $sourceParent)
        foreach ($pattern in @($Exclude)) {
            if ($pattern) {
                $tarArgs += @('--exclude', $pattern)
            }
        }
        $tarArgs += $sourceBase
        try {
            & $tarCmd.Source @tarArgs 2>$null | Out-Null
            $tarExit = $LASTEXITCODE
            if ($tarExit -eq 0 -and (Test-Path -LiteralPath $tmp)) {
                $created = $true
            }
        } catch {
            $created = $false
        }
    }

    if (-not $created) {
        $hasExcludes = @($Exclude | Where-Object { $_ }).Count -gt 0
        if ($hasExcludes) {
            if (Test-Path -LiteralPath $tmp) {
                Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
            }
            Write-PBLog -Message 'Exclude patterns require tar.exe (Windows 10 1803+)' -LogLevel 'ERROR'
            return 1
        }
        try {
            Compress-Archive -Path $sourceFull -DestinationPath $tmp -Force -ErrorAction Stop
            if (Test-Path -LiteralPath $tmp) {
                $created = $true
            }
        } catch {
            $created = $false
        }
    }

    if (-not $created -or -not (Test-Path -LiteralPath $tmp)) {
        if (Test-Path -LiteralPath $tmp) {
            Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
        }
        Write-PBLog -Message 'Failed to create backup archive' -LogLevel 'ERROR'
        return 1
    }

    try {
        Move-Item -LiteralPath $tmp -Destination $target -Force -ErrorAction Stop
    } catch {
        if (Test-Path -LiteralPath $tmp) {
            Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
        }
        Write-PBLog -Message "Failed to move archive into place: $target" -LogLevel 'ERROR'
        return 1
    }

    $hash = ''
    $checksumFile = $target + '.sha256'
    try {
        $hash = (Get-FileHash -LiteralPath $target -Algorithm SHA256 -ErrorAction Stop).Hash.ToLowerInvariant()
        $line = "{0}  {1}{2}" -f $hash, (Split-Path -Leaf $target), "`n"
        $encoding = New-Object System.Text.UTF8Encoding($false)
        [System.IO.File]::WriteAllText($checksumFile, $line, $encoding)
    } catch {
        Write-PBLog -Message 'Warning: could not write checksum file' -LogLevel 'WARNING'
        $checksumFile = ''
    }

    $sizeBytes = 0
    try {
        $sizeBytes = (Get-Item -LiteralPath $target -ErrorAction Stop).Length
    } catch {
        $sizeBytes = 0
    }

    $keepCount = $Keep
    if ($keepCount -le 0 -and $script:KeepBackups -gt 0) {
        $keepCount = $script:KeepBackups
    }
    if ($keepCount -gt 0) {
        Remove-OldPBBackup -Directory $destDirFull -Keep $keepCount -Current $target
    }

    if ($script:JsonMode) {
        Write-PBJson -Data ([ordered]@{
            source        = $sourceFull
            destination   = $target
            size_bytes    = [long]$sizeBytes
            sha256        = $hash
            checksum_file = $checksumFile
        })
    } else {
        Write-PBLog -Message "Backup created successfully: $target" -LogLevel 'SUCCESS'
        if ($checksumFile) {
            Write-PBLog -Message "Checksum saved: $checksumFile" -LogLevel 'SUCCESS'
        }
        Write-PBLog -Message "Backup size: $sizeBytes bytes" -LogLevel 'INFO'
    }
    return 0
}

# ---------------------------------------------------------------------------
# Network operations
# ---------------------------------------------------------------------------

function Get-IPInfoUrl {
    param ([string]$IPAddress)
    $fields = 'success,message,ip,type,country,region,city,latitude,longitude,connection.isp,connection.org'
    return "https://ipwho.is/${IPAddress}?fields=${fields}"
}

function Get-IPInfo {
    param ([string]$IPAddress)

    if ([string]::IsNullOrWhiteSpace($IPAddress)) {
        Write-PBLog -Message 'IP address cannot be empty' -LogLevel 'ERROR'
        return 1
    }
    if (-not (Test-IPAddress -Address $IPAddress)) {
        Write-PBLog -Message "Invalid IP address: $IPAddress" -LogLevel 'ERROR'
        return 1
    }

    Write-PBLog -Message "Looking up IP information for $IPAddress..." -LogLevel 'INFO'

    $response = $null
    try {
        $url = Get-IPInfoUrl -IPAddress $IPAddress
        $response = Invoke-RestMethod -Uri $url -TimeoutSec 10 -ErrorAction Stop
    } catch {
        Write-PBLog -Message "Failed to retrieve location for IP: $IPAddress ($($_.Exception.Message))" -LogLevel 'ERROR'
        return 1
    }

    if (-not $response -or -not $response.success) {
        $apiMessage = ''
        if ($response -and $response.message) {
            $apiMessage = [string]$response.message
        }
        if ($apiMessage) {
            Write-PBLog -Message "Failed to retrieve location for IP ${IPAddress}: $apiMessage" -LogLevel 'ERROR'
        } else {
            Write-PBLog -Message "Failed to retrieve location for IP: $IPAddress" -LogLevel 'ERROR'
        }
        return 1
    }

    $result = [ordered]@{
        ip     = [string]$response.ip
        status = 'success'
        type   = [string]$response.type
        country = [string]$response.country
        region = [string]$response.region
        city   = [string]$response.city
        isp    = ''
        org    = ''
        lat    = $response.latitude
        lon    = $response.longitude
    }
    if ($response.connection) {
        if ($response.connection.isp) { $result.isp = [string]$response.connection.isp }
        if ($response.connection.org) { $result.org = [string]$response.connection.org }
    }

    if ($script:JsonMode) {
        Write-PBJson -Data $result
    } else {
        Write-PBLog -Message "IP: $($result.ip)" -LogLevel 'SUCCESS'
        Write-PBLog -Message "Status: $($result.status)" -LogLevel 'SUCCESS'
        Write-PBLog -Message ("Location: {0}, {1}, {2}" -f $result.city, $result.region, $result.country) -LogLevel 'SUCCESS'
        Write-PBLog -Message "ISP: $($result.isp)" -LogLevel 'SUCCESS'
        Write-PBLog -Message "Organisation: $($result.org)" -LogLevel 'SUCCESS'
        Write-PBLog -Message "Longitude and Latitude: $($result.lon), $($result.lat)" -LogLevel 'SUCCESS'
    }
    return 0
}

function Get-NetworkStat {
    $items = @()

    $adapters = @()
    try {
        $adapters = @(Get-NetAdapter -Physical -ErrorAction Stop | Where-Object { $_.Status -eq 'Up' })
    } catch {
        $adapters = @()
    }

    if ($adapters.Count -gt 0) {
        foreach ($adapter in $adapters) {
            try {
                $stats = Get-NetAdapterStatistics -Name $adapter.Name -ErrorAction Stop
                $rx = [long]$stats.ReceivedBytes
                $tx = [long]$stats.SentBytes
                $items += [ordered]@{
                    interface = [string]$adapter.Name
                    rx_bytes  = $rx
                    tx_bytes  = $tx
                    rx_mb     = [math]::Round($rx / 1MB, 2)
                    tx_mb     = [math]::Round($tx / 1MB, 2)
                }
            } catch {
                # Skip adapter if statistics are unavailable
                $null = $_
            }
        }
    }

    if ($items.Count -eq 0) {
        try {
            $interfaces = [System.Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces()
            foreach ($nic in $interfaces) {
                if ($nic.OperationalStatus -ne [System.Net.NetworkInformation.OperationalStatus]::Up) {
                    continue
                }
                if ($nic.NetworkInterfaceType -eq [System.Net.NetworkInformation.NetworkInterfaceType]::Loopback) {
                    continue
                }
                $nicStats = $nic.GetIPStatistics()
                $rx = [long]$nicStats.BytesReceived
                $tx = [long]$nicStats.BytesSent
                $items += [ordered]@{
                    interface = [string]$nic.Name
                    rx_bytes  = $rx
                    tx_bytes  = $tx
                    rx_mb     = [math]::Round($rx / 1MB, 2)
                    tx_mb     = [math]::Round($tx / 1MB, 2)
                }
            }
        } catch {
            $items = @()
        }
    }

    if ($items.Count -eq 0) {
        Write-PBLog -Message 'No active network interfaces found' -LogLevel 'ERROR'
        return 1
    }

    if ($script:JsonMode) {
        Write-PBJson -Data @($items)
    } else {
        foreach ($item in $items) {
            Write-PBLog -Message ("Interface: {0} - RX: {1} MB, TX: {2} MB" -f $item.interface, $item.rx_mb, $item.tx_mb) -LogLevel 'SUCCESS'
        }
    }
    return 0
}

# ---------------------------------------------------------------------------
# PDF protection
# ---------------------------------------------------------------------------

function Protect-Pdf {
    param (
        [string]$FilePath,
        [System.Security.SecureString]$Password,
        [switch]$Force
    )

    if ([string]::IsNullOrWhiteSpace($FilePath)) {
        Write-PBLog -Message 'PDF file path cannot be empty' -LogLevel 'ERROR'
        return 1
    }
    if (-not (Test-Path -LiteralPath $FilePath)) {
        Write-PBLog -Message "PDF file not found: $FilePath" -LogLevel 'ERROR'
        return 1
    }
    if (-not (Test-Path -LiteralPath $FilePath -PathType Leaf)) {
        Write-PBLog -Message "Not a regular file: $FilePath" -LogLevel 'ERROR'
        return 1
    }
    if ($FilePath -notmatch '(?i)\.pdf$') {
        Write-PBLog -Message "File must have a .pdf extension: $FilePath" -LogLevel 'ERROR'
        return 1
    }
    $qpdf = Get-Command -Name 'qpdf' -ErrorAction SilentlyContinue
    if (-not $qpdf) {
        Write-PBLog -Message 'qpdf not found. Install qpdf to protect PDFs: choco install qpdf' -LogLevel 'ERROR'
        return 1
    }

    if ($null -eq $Password -or $Password.Length -eq 0) {
        Write-PBLog -Message 'Password cannot be empty' -LogLevel 'ERROR'
        return 1
    }

    $plainSecret = ConvertFrom-SecureValue -SecureValue $Password
    try {
        $outputFile = $FilePath.Substring(0, $FilePath.Length - 4) + '_protected.pdf'
        if ((Test-Path -LiteralPath $outputFile) -and -not ($Force -or $script:AssumeYes)) {
            $answer = Read-PBInput ("Output already exists: {0}. Overwrite? [y/N]: " -f $outputFile)
            if ($null -eq $answer) {
                Invoke-EOFMessaging
                return 1
            }
            if ($answer -notmatch '^(?i)y(es)?$') {
                Write-PBLog -Message 'Cancelled.' -LogLevel 'INFO'
                return 1
            }
        }

        Write-PBLog -Message 'Note: qpdf receives the password as a command-line argument; it may be visible in the process list.' -LogLevel 'WARNING'
        $exitCode = 0
        try {
            & $qpdf.Source --encrypt $plainSecret $plainSecret 256 -- $FilePath $outputFile 2>$null | Out-Null
            if ($null -ne $LASTEXITCODE) {
                $exitCode = [int]$LASTEXITCODE
            }
        } catch {
            $exitCode = 1
        }

        if ($exitCode -eq 0 -and (Test-Path -LiteralPath $outputFile) -and ((Get-Item -LiteralPath $outputFile).Length -gt 0)) {
            if ($script:JsonMode) {
                Write-PBJson -Data ([ordered]@{
                    input  = $FilePath
                    output = $outputFile
                    status = 'protected'
                })
            } else {
                Write-PBLog -Message "PDF protected successfully: $outputFile" -LogLevel 'SUCCESS'
            }
            return 0
        }
        Write-PBLog -Message "Failed to protect PDF (qpdf exit code $exitCode)" -LogLevel 'ERROR'
        return 1
    } finally {
        $plainSecret = $null
    }
}

# ---------------------------------------------------------------------------
# Menu
# ---------------------------------------------------------------------------

function Show-Menu {
    if (-not [Console]::IsOutputRedirected) {
        try { Clear-Host } catch { $null = $_ }
    }
    Write-Ui -Text '=== System Utility Script ===' -Color Cyan
    Write-Ui -Text '1. Kill Process'
    Write-Ui -Text '2. System Health Check'
    Write-Ui -Text '3. Free Space Monitoring'
    Write-Ui -Text '4. PDF Password Protection'
    Write-Ui -Text '5. Retrieve File Hash'
    Write-Ui -Text '6. IP Location Lookup'
    Write-Ui -Text '7. Get Network Stats'
    Write-Ui -Text '8. Backup Files'
    Write-Ui -Text '9. Exit'
    Write-Ui -Text '========='
    Write-Ui -Text ''
}

function Start-InteractiveMenu {
    Initialize-Runtime
    Write-PBLog -Message 'PowerBash Utility Script started on Windows' -LogLevel 'SUCCESS'

    while ($true) {
        Show-Menu
        $choice = Read-PBInput 'Enter your choice (1-9): '
        if ($null -eq $choice) {
            Invoke-EOFMessaging
            return 0
        }

        switch ($choice.Trim()) {
            '1' {
                $processName = Read-PBInput 'Enter process name to kill (e.g., notepad): '
                if ($null -eq $processName) { Invoke-EOFMessaging; return 0 }
                $null = Stop-ProcessByName -ProcessName $processName
            }
            '2' { $null = Get-SystemHealth }
            '3' {
                $drive = Read-PBInput 'Enter drive letter to check (default C:): '
                if ($null -eq $drive) { Invoke-EOFMessaging; return 0 }
                if (-not $drive) { $drive = 'C:' }
                $null = Get-FreeSpace -DriveLetter $drive
            }
            '4' {
                $filePath = Read-PBInput 'Enter full path to PDF file: '
                if ($null -eq $filePath) { Invoke-EOFMessaging; return 0 }
                $password = Read-Host -Prompt 'Enter password for PDF' -AsSecureString
                $confirm = Read-Host -Prompt 'Confirm password' -AsSecureString
                $p1 = ConvertFrom-SecureValue -SecureValue $password
                $p2 = ConvertFrom-SecureValue -SecureValue $confirm
                if ($p1 -ne $p2) {
                    Write-PBLog -Message 'Passwords do not match' -LogLevel 'ERROR'
                } else {
                    $secure = ConvertTo-Secret -Text $p1
                    $p1 = $null
                    $p2 = $null
                    $null = Protect-Pdf -FilePath $filePath -Password $secure
                }
            }
            '5' {
                $filePath = Read-PBInput 'Enter full path to file for hash: '
                if ($null -eq $filePath) { Invoke-EOFMessaging; return 0 }
                $null = Get-FileHashValue -FilePath $filePath
            }
            '6' {
                $ipAddress = Read-PBInput 'Enter IP address for location lookup: '
                if ($null -eq $ipAddress) { Invoke-EOFMessaging; return 0 }
                $null = Get-IPInfo -IPAddress $ipAddress
            }
            '7' { $null = Get-NetworkStat }
            '8' {
                $sourcePath = Read-PBInput 'Enter source path to backup: '
                if ($null -eq $sourcePath) { Invoke-EOFMessaging; return 0 }
                $destPath = Read-PBInput 'Enter destination directory or .zip file (default: ~/Backups/backup_<timestamp>.zip): '
                if ($null -eq $destPath) { Invoke-EOFMessaging; return 0 }
                $null = Backup-File -SourcePath $sourcePath -DestinationPath $destPath
            }
            '9' {
                Write-PBLog -Message 'Exiting script...' -LogLevel 'INFO'
                Write-Ui -Text 'Goodbye!' -Color Cyan
                return 0
            }
            default {
                Write-PBLog -Message 'Invalid choice. Please select 1-9.' -LogLevel 'ERROR'
            }
        }

        if (-not [Console]::IsInputRedirected) {
            Write-Ui -Text ''
            $null = Read-PBInput 'Press Enter to continue...'
        }
    }
}

# ---------------------------------------------------------------------------
# Command line interface
# ---------------------------------------------------------------------------

function Show-PBUsage {
    $text = @'
PowerBash - cross-platform system utility scripts

Usage:
  script.ps1 [options]                      Start the interactive menu
  script.ps1 [options] <command> [args]

Commands:
  kill <name> [--yes]                      Terminate processes by exact name
  health                                   Show CPU, memory, swap and uptime
  disk [drive|--all]                       Show free space for a drive (default: C:) or all drives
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
  POWERBASH_LOG_DIR            Log directory (default: <script dir>\Logs)
  POWERBASH_LOG_RETENTION_DAYS Delete POWERBASH_*.log older than N days (default: 30)
  POWERBASH_BACKUP_DIR         Default backup directory (default: %USERPROFILE%\Backups)
  POWERBASH_THRESHOLD_GB       Free space warning threshold in GB (default: 30)
  POWERBASH_SAMPLE_INTERVAL    CPU sampling interval in seconds for 'health' (default: 1)

Exit codes:
  0 success, 1 error, 2 usage error, 3 hash mismatch
'@
    [Console]::Out.WriteLine($text)
}

function Invoke-PBCli {
    param ([string[]]$ArgumentList)

    $positional = New-Object System.Collections.Generic.List[string]
    $excludePatterns = New-Object System.Collections.Generic.List[string]
    $algorithm = 'sha256'
    $expectedHash = ''
    $argumentList = @($ArgumentList)
    $i = 0
    $endOfOptions = $false

    while ($i -lt $argumentList.Count) {
        $arg = [string]$argumentList[$i]
        if ($endOfOptions) {
            $positional.Add($arg)
            $i++
            continue
        }
        switch -Exact ($arg) {
            '--json'        { $script:JsonMode = $true }
            '--yes'         { $script:AssumeYes = $true }
            '-y'            { $script:AssumeYes = $true }
            '--dry-run'     { $script:DryRun = $true }
            '-n'            { $script:DryRun = $true }
            '--all'         { $script:AllDrives = $true }
            '-a'            { $script:AllDrives = $true }
            '--no-color'    { $script:NoColor = $true }
            '--password-stdin' { $script:PasswordStdin = $true }
            '--help'        { Show-PBUsage; return 0 }
            '-h'            { Show-PBUsage; return 0 }
            '--version'     { [Console]::Out.WriteLine("PowerBash $($script:Version)"); return 0 }
            '-V'            { [Console]::Out.WriteLine("PowerBash $($script:Version)"); return 0 }
            '--' {
                $endOfOptions = $true
            }
            '--algorithm' {
                if ($i + 1 -ge $argumentList.Count) {
                    Write-PBLog -Message '--algorithm requires a value' -LogLevel 'ERROR'
                    return 2
                }
                $algorithm = [string]$argumentList[$i + 1]
                $i++
            }
            '--algo' {
                if ($i + 1 -ge $argumentList.Count) {
                    Write-PBLog -Message '--algo requires a value' -LogLevel 'ERROR'
                    return 2
                }
                $algorithm = [string]$argumentList[$i + 1]
                $i++
            }
            '--check' {
                if ($i + 1 -ge $argumentList.Count) {
                    Write-PBLog -Message '--check requires a hash value' -LogLevel 'ERROR'
                    return 2
                }
                $expectedHash = [string]$argumentList[$i + 1]
                $i++
            }
            '--keep' {
                if ($i + 1 -ge $argumentList.Count) {
                    Write-PBLog -Message '--keep requires a non-negative integer' -LogLevel 'ERROR'
                    return 2
                }
                $keepValue = 0
                if (-not [int]::TryParse([string]$argumentList[$i + 1], [ref]$keepValue) -or $keepValue -lt 0) {
                    Write-PBLog -Message '--keep requires a non-negative integer' -LogLevel 'ERROR'
                    return 2
                }
                $script:KeepBackups = $keepValue
                $i++
            }
            '--exclude' {
                if ($i + 1 -ge $argumentList.Count) {
                    Write-PBLog -Message '--exclude requires a pattern' -LogLevel 'ERROR'
                    return 2
                }
                $excludePatterns.Add([string]$argumentList[$i + 1])
                $i++
            }
            '--interval' {
                if ($i + 1 -ge $argumentList.Count) {
                    Write-PBLog -Message '--interval requires a number' -LogLevel 'ERROR'
                    return 2
                }
                $interval = 0.0
                if (-not [double]::TryParse([string]$argumentList[$i + 1], [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$interval) -or $interval -le 0) {
                    Write-PBLog -Message '--interval requires a positive number' -LogLevel 'ERROR'
                    return 2
                }
                $script:SampleInterval = $interval
                $i++
            }
            default {
                if ($arg -like '-*' -and -not $endOfOptions) {
                    Write-PBLog -Message "Unknown option: $arg" -LogLevel 'ERROR'
                    Show-PBUsage
                    return 2
                }
                $positional.Add($arg)
            }
        }
        $i++
    }

    if ($positional.Count -eq 0) {
        if ($argumentList.Count -eq 0) {
            return (Start-InteractiveMenu)
        }
        Write-PBLog -Message 'No command specified' -LogLevel 'ERROR'
        Show-PBUsage
        return 2
    }

    $command = $positional[0].ToLowerInvariant()
    Initialize-Runtime

    $rc = 0
    switch ($command) {
        'kill' {
            $procName = ''
            if ($positional.Count -gt 1) { $procName = $positional[1] }
            $rc = Stop-ProcessByName -ProcessName $procName
        }
        'health' {
            $rc = Get-SystemHealth
        }
        'disk' {
            if ($script:AllDrives) {
                $rc = Get-AllDiskSpace
            } else {
                $driveArg = 'C:'
                if ($positional.Count -gt 1) { $driveArg = $positional[1] }
                $rc = Get-FreeSpace -DriveLetter $driveArg
            }
        }
        'hash' {
            $fileArg = ''
            if ($positional.Count -gt 1) { $fileArg = $positional[1] }
            $rc = Get-FileHashValue -FilePath $fileArg -Algorithm $algorithm -ExpectedHash $expectedHash
        }
        'ip' {
            $ipArg = ''
            if ($positional.Count -gt 1) { $ipArg = $positional[1] }
            $rc = Get-IPInfo -IPAddress $ipArg
        }
        'net' {
            $rc = Get-NetworkStat
        }
        'backup' {
            $srcArg = ''
            $dstArg = ''
            if ($positional.Count -gt 1) { $srcArg = $positional[1] }
            if ($positional.Count -gt 2) { $dstArg = $positional[2] }
            $rc = Backup-File -SourcePath $srcArg -DestinationPath $dstArg -Exclude @($excludePatterns.ToArray()) -Keep $script:KeepBackups
        }
        'pdf' {
            $pdfArg = ''
            if ($positional.Count -gt 1) { $pdfArg = $positional[1] }
            if ($script:PasswordStdin) {
                $line = [Console]::In.ReadLine()
                if ($null -eq $line -or $line.Length -eq 0) {
                    Write-PBLog -Message 'Password cannot be empty' -LogLevel 'ERROR'
                    return 1
                }
                $secure = ConvertTo-Secret -Text $line
                $line = $null
                $rc = Protect-Pdf -FilePath $pdfArg -Password $secure
            } else {
                $password = Read-Host -Prompt 'Enter password for PDF' -AsSecureString
                $confirm = Read-Host -Prompt 'Confirm password' -AsSecureString
                $p1 = ConvertFrom-SecureValue -SecureValue $password
                $p2 = ConvertFrom-SecureValue -SecureValue $confirm
                if ($p1 -ne $p2) {
                    Write-PBLog -Message 'Passwords do not match' -LogLevel 'ERROR'
                    $rc = 1
                } else {
                    $secure = ConvertTo-Secret -Text $p1
                    $p1 = $null
                    $p2 = $null
                    $rc = Protect-Pdf -FilePath $pdfArg -Password $secure
                }
            }
        }
        'help' {
            Show-PBUsage
            $rc = 0
        }
        default {
            Write-PBLog -Message "Unknown command: $command" -LogLevel 'ERROR'
            Show-PBUsage
            $rc = 2
        }
    }
    return $rc
}

function Invoke-PBMain {
    param ([string[]]$ArgumentList)
    return (Invoke-PBCli -ArgumentList $ArgumentList)
}

if ($script:InvocationName -ne '.') {
    $mainArgs = @()
    if ($args) { $mainArgs = @($args | ForEach-Object { [string]$_ }) }
    exit (Invoke-PBMain -ArgumentList $mainArgs)
}
