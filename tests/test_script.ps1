# Automated tests for PowerBash script.ps1
# Runs on Windows PowerShell 5.1+ and PowerShell 7. No external test framework.
#
# Usage: powershell -NoProfile -ExecutionPolicy Bypass -File tests/test_script.ps1

$ErrorActionPreference = 'Stop'

$ScriptPath = Join-Path (Split-Path -Parent $PSScriptRoot) 'script.ps1'
if (-not (Test-Path -LiteralPath $ScriptPath)) {
    Write-Host "script.ps1 not found at $ScriptPath"
    exit 1
}

$WorkDir = Join-Path ([System.IO.Path]::GetTempPath()) ("pb_ps_tests_" + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $WorkDir -Force | Out-Null
$env:POWERBASH_LOG_DIR = Join-Path $WorkDir 'logs'
$env:POWERBASH_SAMPLE_INTERVAL = '0.2'

$script:TestsRun = 0
$script:TestsFailed = 0
$script:Failures = New-Object System.Collections.Generic.List[string]
$script:CurrentTest = ''
$script:ScriptFunctions = @()

# Dot-source the script under test (its CLI entry point is skipped when dot-sourced)
. $ScriptPath
# Remember functions defined by script.ps1 so the runner only executes our Test-* functions
$script:ScriptFunctions = @(Get-ChildItem -Path 'Function:' | ForEach-Object { $_.Name })

# Point runtime state at the temp workspace
$script:LogDir = Join-Path $WorkDir 'logs'
$script:LogFile = $null
$script:NoColor = $true
$script:JsonMode = $false
$script:AssumeYes = $false
$script:DryRun = $false
$script:AllDrives = $false
$script:KeepBackups = 0
$script:SampleInterval = 0.2

# ---------------------------------------------------------------------------
# Harness helpers
# ---------------------------------------------------------------------------

function Fail-Test {
    param ([string]$Message)
    $script:TestsFailed++
    $script:Failures.Add("[$($script:CurrentTest)] $Message")
    Write-Host "  FAIL [$($script:CurrentTest)]: $Message"
}

function Assert-Equal {
    param ($Expected, $Actual, [string]$Label = 'value')
    if ("$Expected" -ceq "$Actual") { return }
    if ($null -eq $Expected -and $null -eq $Actual) { return }
    Fail-Test "${Label}: expected [$Expected], got [$Actual]"
}

function Assert-True {
    param ([bool]$Condition, [string]$Label = 'condition')
    if (-not $Condition) { Fail-Test "${Label}: expected true" }
}

function Assert-False {
    param ([bool]$Condition, [string]$Label = 'condition')
    if ($Condition) { Fail-Test "${Label}: expected false" }
}

function Assert-Contains {
    param ([string]$Haystack, [string]$Needle, [string]$Label = 'output')
    if ([string]::IsNullOrEmpty($Haystack) -or $Haystack.IndexOf($Needle, [System.StringComparison]::OrdinalIgnoreCase) -lt 0) {
        Fail-Test "${Label}: missing [$Needle]"
    }
}

function Assert-FileExists {
    param ([string]$PathValue)
    if (-not (Test-Path -LiteralPath $PathValue)) { Fail-Test "expected file to exist: $PathValue" }
}

function Assert-FileMissing {
    param ([string]$PathValue)
    if (Test-Path -LiteralPath $PathValue) { Fail-Test "expected file to not exist: $PathValue" }
}

function ConvertTo-JsonProp {
    param ([string]$Json, [string]$Name)
    if ([string]::IsNullOrWhiteSpace($Json)) { return $null }
    try {
        $obj = $Json | ConvertFrom-Json
    } catch {
        return $null
    }
    if ($null -eq $obj) { return $null }
    $prop = $obj.PSObject.Properties[$Name]
    if ($null -eq $prop) { return $null }
    return $prop.Value
}

function Assert-ValidJson {
    param ([string]$Json)
    if ([string]::IsNullOrWhiteSpace($Json)) { return $false }
    try {
        $null = $Json | ConvertFrom-Json
        return $true
    } catch {
        return $false
    }
}

function Invoke-Captured {
    param ([scriptblock]$Block)
    $stdout = New-Object System.IO.StringWriter
    $stderr = New-Object System.IO.StringWriter
    $oldOut = [Console]::Out
    $oldErr = [Console]::Error
    try {
        [Console]::SetOut($stdout)
        [Console]::SetError($stderr)
        & $Block | Out-Null
    } finally {
        [Console]::SetOut($oldOut)
        [Console]::SetError($oldErr)
    }
    return [pscustomobject]@{
        Out = $stdout.ToString()
        Err = $stderr.ToString()
    }
}

function Format-ArgForChild {
    param ([string]$Value)
    if ($Value -match '[\s"]') {
        return '"' + ($Value -replace '"', '\"') + '"'
    }
    return $Value
}

function Invoke-PBChild {
    param (
        [string[]]$Arguments = @(),
        [string]$StdinText = $null,
        [int]$TimeoutMs = 60000
    )
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = (Get-Process -Id $PID).Path
    $argString = '-NoProfile -ExecutionPolicy Bypass -File ' + (Format-ArgForChild $ScriptPath)
    foreach ($a in $Arguments) {
        $argString += ' ' + (Format-ArgForChild ([string]$a))
    }
    $psi.Arguments = $argString
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.RedirectStandardInput = $true
    $psi.CreateNoWindow = $true
    $psi.WorkingDirectory = $WorkDir

    $proc = New-Object System.Diagnostics.Process
    $proc.StartInfo = $psi
    $null = $proc.Start()
    try {
        if ($null -ne $StdinText) {
            $proc.StandardInput.Write($StdinText)
        }
        $proc.StandardInput.Close()
        $outTask = $proc.StandardOutput.ReadToEndAsync()
        $errTask = $proc.StandardError.ReadToEndAsync()
        if (-not $proc.WaitForExit($TimeoutMs)) {
            try { $proc.Kill() } catch { }
            return [pscustomobject]@{ ExitCode = -1; StdOut = ''; StdErr = 'TIMEOUT'; TimedOut = $true }
        }
        return [pscustomobject]@{
            ExitCode = $proc.ExitCode
            StdOut = $outTask.Result
            StdErr = $errTask.Result
            TimedOut = $false
        }
    } finally {
        $proc.Dispose()
    }
}

# ---------------------------------------------------------------------------
# Unit tests: validation
# ---------------------------------------------------------------------------

function Test-IPAddressValidation {
    foreach ($ip in @('8.8.8.8', '0.0.0.0', '255.255.255.255', '192.168.1.1', '::1', '2001:db8::1', '2001:4860:4860::8888', 'fe80::1')) {
        Assert-True (Test-IPAddress -Address $ip) "expected valid: $ip"
    }
    foreach ($ip in @('', '8.8.8', '8.8.8.8.8', '256.1.1.1', '1.2.3.256', '8.8.8.8?fields=country', '8.8.8.8/24', 'abc.def.ghi.jkl', ':::', '2001:db8:::1', 'gggg::1', '12345::1', '1:2:3:4:5:6:7', '1:2:3:4:5:6:7:8:9', '2001:db8::1::2')) {
        Assert-False (Test-IPAddress -Address $ip) "expected invalid: $ip"
    }
}

function Test-DriveLetterValidation {
    Assert-Equal 'C:' (ConvertTo-DriveLetter -Drive 'C') 'letter only'
    Assert-Equal 'D:' (ConvertTo-DriveLetter -Drive 'd:') 'lower with colon'
    Assert-Equal 'C:' (ConvertTo-DriveLetter -Drive '  c ') 'whitespace trimmed'
    Assert-Equal 'C:' (ConvertTo-DriveLetter -Drive '') 'empty defaults to C:'
    Assert-True ($null -eq (ConvertTo-DriveLetter -Drive "C:' OR 1=1")) 'injection rejected'
    Assert-True ($null -eq (ConvertTo-DriveLetter -Drive 'C:\Windows')) 'path rejected'
}

function Test-PathInsideCheck {
    $parent = Join-Path $WorkDir 'contain'
    $child = Join-Path $parent 'nested\file.zip'
    $sibling = Join-Path $WorkDir 'contain2\file.zip'
    Assert-True (Test-PathInside -Child $child -Parent $parent) 'nested child is inside'
    Assert-True (Test-PathInside -Child $parent -Parent $parent) 'same path is inside'
    Assert-False (Test-PathInside -Child $sibling -Parent $parent) 'prefix sibling is not inside'
}

function Test-SecretRoundtrip {
    $secret = ConvertTo-Secret -Text 'p@ss word!'
    Assert-Equal 10 $secret.Length 'secure string length'
    Assert-Equal 'p@ss word!' (ConvertFrom-SecureValue -SecureValue $secret) 'roundtrip value'
    Assert-Equal '' (ConvertFrom-SecureValue -SecureValue (ConvertTo-Secret -Text '')) 'empty secret'
}

# ---------------------------------------------------------------------------
# Unit tests: logging
# ---------------------------------------------------------------------------

function Test-WriteLogFormatAndFile {
    $logFile = Join-Path $WorkDir 'format.log'
    $script:LogFile = $logFile
    $script:JsonMode = $false
    $null = Invoke-Captured { Write-PBLog -Message 'hello unit test' -LogLevel 'SUCCESS' }
    $content = Get-Content -LiteralPath $logFile -ErrorAction SilentlyContinue
    Assert-True ($null -ne $content) 'log file created'
    if ($content) {
        $line = (@($content) | Select-Object -Last 1)
        Assert-True ($line -match '^\[\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}\] \[SUCCESS\] hello unit test$') "log format: $line"
    }
    $script:LogFile = $null
}

function Test-WriteLogJsonGoesToStderr {
    $script:LogFile = Join-Path $WorkDir 'jsonmode.log'
    $script:JsonMode = $true
    $cap = Invoke-Captured { Write-PBLog -Message 'json mode message' -LogLevel 'INFO' }
    $script:JsonMode = $false
    $script:LogFile = $null
    Assert-Equal '' $cap.Out.Trim() 'stdout stays empty in JSON mode'
    Assert-Contains $cap.Err 'json mode message' 'log written to stderr in JSON mode'
}

# ---------------------------------------------------------------------------
# Unit tests: hashing
# ---------------------------------------------------------------------------

function Test-FileHashKnownValue {
    $file = Join-Path $WorkDir 'hash_me.txt'
    [System.IO.File]::WriteAllText($file, "hello world`n")
    $expected = (Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash.ToLowerInvariant()

    $script:JsonMode = $true
    $cap = Invoke-Captured { $script:HashRc = Get-FileHashValue -FilePath $file }
    $script:JsonMode = $false

    Assert-True (Assert-ValidJson $cap.Out) "valid JSON: $($cap.Out)"
    Assert-Equal $expected (ConvertTo-JsonProp $cap.Out 'hash') 'sha256 value'
    Assert-Equal 'SHA256' (ConvertTo-JsonProp $cap.Out 'algorithm') 'algorithm label'
    Assert-Equal 'ok' (ConvertTo-JsonProp $cap.Out 'status') 'status'
}

function Test-FileHashCheckMatchMismatch {
    $file = Join-Path $WorkDir 'check_me.txt'
    [System.IO.File]::WriteAllText($file, "verify me`n")
    $expected = (Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash.ToLowerInvariant()

    $script:JsonMode = $true
    $cap = Invoke-Captured { $script:HashRc = Get-FileHashValue -FilePath $file -ExpectedHash $expected }
    Assert-Equal 0 $script:HashRc 'match rc'
    Assert-Equal 'match' (ConvertTo-JsonProp $cap.Out 'status') 'match status'

    $cap = Invoke-Captured { $script:HashRc = Get-FileHashValue -FilePath $file -ExpectedHash ('0' * 64) }
    $script:JsonMode = $false
    Assert-Equal 3 $script:HashRc 'mismatch rc'
    Assert-Equal 'mismatch' (ConvertTo-JsonProp $cap.Out 'status') 'mismatch status'
}

function Test-FileHashErrors {
    $rc = 0
    $cap = Invoke-Captured { $script:HashRc = Get-FileHashValue -FilePath '' }
    Assert-Equal 1 $script:HashRc 'empty path rc'

    $cap = Invoke-Captured { $script:HashRc = Get-FileHashValue -FilePath (Join-Path $WorkDir 'missing.txt') }
    Assert-Equal 1 $script:HashRc 'missing file rc'

    $file = Join-Path $WorkDir 'algo.txt'
    [System.IO.File]::WriteAllText($file, 'x')
    $script:JsonMode = $true
    $cap = Invoke-Captured { $script:HashRc = Get-FileHashValue -FilePath $file -Algorithm 'nope' }
    $script:JsonMode = $false
    Assert-Equal 2 $script:HashRc 'unsupported algorithm rc'
    Assert-Contains ($cap.Out + $cap.Err) 'Unsupported algorithm' 'error message'

    $script:JsonMode = $true
    $cap = Invoke-Captured { $script:HashRc = Get-FileHashValue -FilePath $file -Algorithm 'md5' }
    $script:JsonMode = $false
    Assert-Equal 0 $script:HashRc 'md5 rc'
    Assert-Equal 'MD5' (ConvertTo-JsonProp $cap.Out 'algorithm') 'md5 label'
}

# ---------------------------------------------------------------------------
# Unit tests: disk and health
# ---------------------------------------------------------------------------

function Test-FreeSpaceRealDrive {
    $script:JsonMode = $true
    $cap = Invoke-Captured { $script:DiskRc = Get-FreeSpace -DriveLetter 'C:' }
    $script:JsonMode = $false
    Assert-Equal 0 $script:DiskRc 'drive rc'
    Assert-True (Assert-ValidJson $cap.Out) "valid JSON: $($cap.Out)"
    Assert-Equal 'C:' (ConvertTo-JsonProp $cap.Out 'mount') 'mount'
    $total = ConvertTo-JsonProp $cap.Out 'total_gb'
    Assert-True ([double]$total -gt 0) 'total_gb > 0'
}

function Test-FreeSpaceInvalidDrive {
    $cap = Invoke-Captured { $script:DiskRc = Get-FreeSpace -DriveLetter "C:' OR 1=1" }
    Assert-Equal 1 $script:DiskRc 'invalid drive rc'
    Assert-Contains ($cap.Out + $cap.Err) 'Invalid drive letter' 'error message'
}

function Test-SystemHealthJson {
    $script:JsonMode = $true
    $cap = Invoke-Captured { $script:HealthRc = Get-SystemHealth }
    $script:JsonMode = $false
    Assert-Equal 0 $script:HealthRc 'health rc'
    Assert-True (Assert-ValidJson $cap.Out) "valid JSON: $($cap.Out)"
    $cpu = ConvertTo-JsonProp $cap.Out 'cpu_percent'
    Assert-True ($null -ne $cpu -and [double]$cpu -ge 0 -and [double]$cpu -le 100) "cpu_percent in range: $cpu"
    $mem = ConvertTo-JsonProp $cap.Out 'memory_total_gb'
    Assert-True ([double]$mem -gt 0) 'memory_total_gb > 0'
}

# ---------------------------------------------------------------------------
# Unit tests: backups
# ---------------------------------------------------------------------------

function Get-ArchiveEntryName {
    param ([string]$ZipPath)
    Add-Type -AssemblyName System.IO.Compression.FileSystem -ErrorAction SilentlyContinue
    $archive = [System.IO.Compression.ZipFile]::OpenRead($ZipPath)
    try {
        return @($archive.Entries | ForEach-Object { $_.FullName })
    } finally {
        $archive.Dispose()
    }
}

function Test-BackupCreatesZipAndChecksum {
    $src = Join-Path $WorkDir 'bk_src'
    $dst = Join-Path $WorkDir 'bk_dst'
    New-Item -ItemType Directory -Path (Join-Path $src 'sub'), $dst -Force | Out-Null
    [System.IO.File]::WriteAllText((Join-Path $src 'a.txt'), 'hello')
    [System.IO.File]::WriteAllText((Join-Path $src 'sub\b.txt'), 'world')

    $script:JsonMode = $true
    $cap = Invoke-Captured { $script:BkRc = Backup-File -SourcePath $src -DestinationPath $dst }
    $script:JsonMode = $false

    Assert-Equal 0 $script:BkRc 'backup rc'
    Assert-True (Assert-ValidJson $cap.Out) "valid JSON: $($cap.Out)"
    $zip = [string](ConvertTo-JsonProp $cap.Out 'destination')
    $sum = [string](ConvertTo-JsonProp $cap.Out 'checksum_file')
    Assert-FileExists $zip
    Assert-FileExists $sum
    $entries = Get-ArchiveEntryName -ZipPath $zip
    Assert-True (($entries | Where-Object { $_ -like 'bk_src/a.txt' }).Count -eq 1) 'archive keeps relative root'
    Assert-True (($entries | Where-Object { $_ -like 'bk_src/sub/b.txt' }).Count -eq 1) 'archive keeps nested file'
    $expectedHash = (Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash.ToLowerInvariant()
    $sumText = [System.IO.File]::ReadAllText($sum)
    Assert-True ($sumText.StartsWith($expectedHash)) 'checksum file matches archive'
}

function Test-BackupExcludePattern {
    $src = Join-Path $WorkDir 'excl_src'
    New-Item -ItemType Directory -Path $src -Force | Out-Null
    [System.IO.File]::WriteAllText((Join-Path $src 'keep.txt'), 'keep')
    [System.IO.File]::WriteAllText((Join-Path $src 'skip.tmp'), 'skip')
    $zip = Join-Path $WorkDir 'excl_out.zip'

    $cap = Invoke-Captured { $script:BkRc = Backup-File -SourcePath $src -DestinationPath $zip -Exclude @('*.tmp') }
    Assert-Equal 0 $script:BkRc 'backup rc'
    $entries = Get-ArchiveEntryName -ZipPath $zip
    Assert-True (($entries | Where-Object { $_ -like '*keep.txt' }).Count -ge 1) 'kept file present'
    Assert-True (($entries | Where-Object { $_ -like '*skip.tmp' }).Count -eq 0) 'excluded file absent'
}

function Test-BackupRefusesDestinationInsideSource {
    $src = Join-Path $WorkDir 'inside_src'
    New-Item -ItemType Directory -Path $src -Force | Out-Null
    [System.IO.File]::WriteAllText((Join-Path $src 'file.txt'), 'x')
    $cap = Invoke-Captured { $script:BkRc = Backup-File -SourcePath $src -DestinationPath (Join-Path $src 'nested\out.zip') }
    Assert-Equal 1 $script:BkRc 'dest inside source rc'
    Assert-Contains ($cap.Out + $cap.Err) 'must not be inside the source' 'error message'
}

function Test-BackupDryRunAndOverwrite {
    $src = Join-Path $WorkDir 'dry_src'
    $dst = Join-Path $WorkDir 'dry_dst'
    New-Item -ItemType Directory -Path $src, $dst -Force | Out-Null
    [System.IO.File]::WriteAllText((Join-Path $src 'file.txt'), 'x')

    $script:DryRun = $true
    $script:JsonMode = $true
    $cap = Invoke-Captured { $script:BkRc = Backup-File -SourcePath $src -DestinationPath $dst }
    $script:DryRun = $false
    Assert-Equal 0 $script:BkRc 'dry run rc'
    Assert-True (Assert-ValidJson $cap.Out) "dry run JSON: $($cap.Out)"
    Assert-Equal 'True' (ConvertTo-JsonProp $cap.Out 'dry_run') 'dry_run flag'
    $written = @(Get-ChildItem -LiteralPath $dst -Filter '*.zip' -ErrorAction SilentlyContinue)
    Assert-Equal 0 $written.Count 'dry run wrote no archive'

    $custom = Join-Path $dst 'custom.zip'
    [System.IO.File]::WriteAllText($custom, 'old')
    $cap = Invoke-Captured { $script:BkRc = Backup-File -SourcePath $src -DestinationPath $custom }
    Assert-Equal 1 $script:BkRc 'overwrite refused rc'
    Assert-Contains $cap.Err 'already exists' 'overwrite message'

    $script:JsonMode = $true
    $cap = Invoke-Captured { $script:BkRc = Backup-File -SourcePath $src -DestinationPath $custom -Force }
    $script:JsonMode = $false
    Assert-Equal 0 $script:BkRc 'overwrite with force rc'
}

function Test-BackupKeepPrunesOld {
    $src = Join-Path $WorkDir 'keep_src'
    $dst = Join-Path $WorkDir 'keep_dst'
    New-Item -ItemType Directory -Path $src, $dst -Force | Out-Null
    [System.IO.File]::WriteAllText((Join-Path $src 'file.txt'), 'x')
    for ($i = 1; $i -le 3; $i++) {
        $fake = Join-Path $dst ("backup_2020010{0}_000000.zip" -f $i)
        [System.IO.File]::WriteAllText($fake, 'old')
        (Get-Item -LiteralPath $fake).LastWriteTime = (Get-Date).AddDays(-10 - $i)
    }
    $cap = Invoke-Captured { $script:BkRc = Backup-File -SourcePath $src -DestinationPath $dst -Keep 2 }
    Assert-Equal 0 $script:BkRc 'backup rc'
    $count = @(Get-ChildItem -LiteralPath $dst -Filter 'backup_*.zip' -ErrorAction SilentlyContinue).Count
    Assert-Equal 2 $count 'kept newest 2 backups'
}

function Test-BackupMissingSource {
    $cap = Invoke-Captured { $script:BkRc = Backup-File -SourcePath (Join-Path $WorkDir 'nope_src') -DestinationPath (Join-Path $WorkDir 'nope_dst') }
    Assert-Equal 1 $script:BkRc 'missing source rc'
    Assert-Contains ($cap.Out + $cap.Err) 'Source path does not exist' 'error message'
}

# ---------------------------------------------------------------------------
# Unit tests: IP lookup and network
# ---------------------------------------------------------------------------

function Test-IPInfoUrlIsHttps {
    $url = Get-IPInfoUrl -IPAddress '8.8.8.8'
    Assert-True ($url.StartsWith('https://ipwho.is/8.8.8.8?fields=')) "url: $url"
    Assert-False ($url.Contains('http://')) 'no plaintext http'
}

function Test-IPInfoRejectsInjection {
    $cap = Invoke-Captured { $script:IpRc = Get-IPInfo -IPAddress '8.8.8.8?fields=foo' }
    Assert-Equal 1 $script:IpRc 'invalid ip rc'
    Assert-Contains ($cap.Out + $cap.Err) 'Invalid IP address' 'error message'

    $cap = Invoke-Captured { $script:IpRc = Get-IPInfo -IPAddress '' }
    Assert-Equal 1 $script:IpRc 'empty ip rc'
}

function Test-NetworkStatsJson {
    $script:JsonMode = $true
    $cap = Invoke-Captured { $script:NetRc = Get-NetworkStat }
    $script:JsonMode = $false
    Assert-Equal 0 $script:NetRc 'net rc'
    Assert-True (Assert-ValidJson $cap.Out) "valid JSON: $($cap.Out)"
    $parsed = $cap.Out | ConvertFrom-Json
    Assert-True ($null -ne $parsed) 'parsed network json'
    Assert-True (@($parsed).Count -ge 1) 'at least one interface'
}

# ---------------------------------------------------------------------------
# Unit tests: process and PDF validation
# ---------------------------------------------------------------------------

function Test-StopProcessRejectsBadNames {
    $cap = Invoke-Captured { $script:ProcRc = Stop-ProcessByName -ProcessName '' -Force }
    Assert-Equal 1 $script:ProcRc 'empty name rc'
    $cap = Invoke-Captured { $script:ProcRc = Stop-ProcessByName -ProcessName '..\bad' -Force }
    Assert-Equal 1 $script:ProcRc 'path name rc'
    $cap = Invoke-Captured { $script:ProcRc = Stop-ProcessByName -ProcessName 'nosuchproc_xyz123' -Force }
    Assert-Equal 1 $script:ProcRc 'nonexistent rc'
    Assert-Contains ($cap.Out + $cap.Err) 'No process found' 'nonexistent message'
}

function Test-ProtectPdfValidation {
    $cap = Invoke-Captured { $script:PdfRc = Protect-Pdf -FilePath '' -Password (ConvertTo-Secret -Text 'x') }
    Assert-Equal 1 $script:PdfRc 'empty path rc'

    $cap = Invoke-Captured { $script:PdfRc = Protect-Pdf -FilePath (Join-Path $WorkDir 'missing.pdf') -Password (ConvertTo-Secret -Text 'x') }
    Assert-Equal 1 $script:PdfRc 'missing file rc'

    $txt = Join-Path $WorkDir 'notpdf.txt'
    [System.IO.File]::WriteAllText($txt, 'x')
    $cap = Invoke-Captured { $script:PdfRc = Protect-Pdf -FilePath $txt -Password (ConvertTo-Secret -Text 'x') }
    Assert-Equal 1 $script:PdfRc 'wrong extension rc'
}

function Test-ShowMenuHasAllOptions {
    $cap = Invoke-Captured { Show-Menu }
    foreach ($n in 1..9) {
        Assert-Contains $cap.Out "$n. " "menu option $n"
    }
    Assert-Contains $cap.Out '4. PDF Password Protection' 'pdf option at 4'
    Assert-Contains $cap.Out '9. Exit' 'exit option at 9'
}

# ---------------------------------------------------------------------------
# CLI tests (child processes)
# ---------------------------------------------------------------------------

function Test-CliVersionHelpAndErrors {
    $r = Invoke-PBChild -Arguments @('--version')
    Assert-Equal 0 $r.ExitCode '--version rc'
    Assert-Contains $r.StdOut 'PowerBash 1.1.0' 'version text'

    $r = Invoke-PBChild -Arguments @('--help')
    Assert-Equal 0 $r.ExitCode '--help rc'
    Assert-Contains $r.StdOut 'script.ps1 [options] <command>' 'usage line'

    $r = Invoke-PBChild -Arguments @('bogus')
    Assert-Equal 2 $r.ExitCode 'unknown command rc'

    $r = Invoke-PBChild -Arguments @('--nope')
    Assert-Equal 2 $r.ExitCode 'unknown option rc'

    $r = Invoke-PBChild -Arguments @('--json')
    Assert-Equal 2 $r.ExitCode 'options without command rc'

    $r = Invoke-PBChild -Arguments @('hash')
    Assert-Equal 1 $r.ExitCode 'hash without file rc'
}

function Test-CliHashJsonAndCheck {
    $f = Join-Path $WorkDir 'cli_hash.txt'
    [System.IO.File]::WriteAllText($f, "cli hash test`n")
    $expected = (Get-FileHash -LiteralPath $f -Algorithm SHA256).Hash.ToLowerInvariant()

    $r = Invoke-PBChild -Arguments @('--json', 'hash', $f)
    Assert-Equal 0 $r.ExitCode 'hash json rc'
    Assert-True (Assert-ValidJson $r.StdOut) "stdout pure JSON: $($r.StdOut)"
    Assert-Equal $expected (ConvertTo-JsonProp $r.StdOut 'hash') 'hash value'

    $r = Invoke-PBChild -Arguments @('--json', 'hash', $f, '--check', $expected)
    Assert-Equal 0 $r.ExitCode 'check match rc'
    Assert-Equal 'match' (ConvertTo-JsonProp $r.StdOut 'status') 'status match'

    $r = Invoke-PBChild -Arguments @('--json', 'hash', $f, '--check', 'deadbeef')
    Assert-Equal 3 $r.ExitCode 'check mismatch rc'
    Assert-Equal 'mismatch' (ConvertTo-JsonProp $r.StdOut 'status') 'status mismatch'
}

function Test-CliHealthJson {
    $r = Invoke-PBChild -Arguments @('--json', 'health')
    Assert-Equal 0 $r.ExitCode 'health json rc'
    Assert-True (Assert-ValidJson $r.StdOut) "health stdout pure JSON: $($r.StdOut)"
    Assert-Contains $r.StdErr 'Fetching system health' 'logs on stderr'
}

function Test-CliBackupJsonAndDryRun {
    $src = Join-Path $WorkDir 'cli_src'
    $dst = Join-Path $WorkDir 'cli_dst'
    New-Item -ItemType Directory -Path $src -Force | Out-Null
    [System.IO.File]::WriteAllText((Join-Path $src 'data.txt'), 'data')

    $r = Invoke-PBChild -Arguments @('--json', 'backup', $src, $dst)
    Assert-Equal 0 $r.ExitCode 'backup json rc'
    Assert-True (Assert-ValidJson $r.StdOut) "backup stdout pure JSON: $($r.StdOut)"
    $destFile = [string](ConvertTo-JsonProp $r.StdOut 'destination')
    Assert-FileExists $destFile
    Assert-FileExists ($destFile + '.sha256')

    $r = Invoke-PBChild -Arguments @('--json', '--dry-run', 'backup', $src, $dst)
    Assert-Equal 0 $r.ExitCode 'dry run rc'
    Assert-True (Assert-ValidJson $r.StdOut) "dry run JSON: $($r.StdOut)"
    Assert-Equal 'True' (ConvertTo-JsonProp $r.StdOut 'dry_run') 'dry_run flag'
}

function Test-CliInteractiveEofExitsCleanly {
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $r = Invoke-PBChild -Arguments @() -StdinText '' -TimeoutMs 20000
    $sw.Stop()
    Assert-False $r.TimedOut 'interactive menu exited on EOF'
    Assert-Equal 0 $r.ExitCode 'eof exit rc'
    Assert-Contains $r.StdOut '=== System Utility Script ===' 'menu shown'
    Assert-True ($sw.Elapsed.TotalSeconds -lt 15) "eof exit took $([math]::Round($sw.Elapsed.TotalSeconds,1))s"
}

function Test-CliKillCancelAndYes {
    $pingSrc = Join-Path $env:SystemRoot 'System32\ping.exe'
    if (-not (Test-Path -LiteralPath $pingSrc)) {
        Write-Host 'skip test_cli_kill_cancel_and_yes: ping.exe not found'
        return
    }
    $binDir = Join-Path $WorkDir 'kill_test'
    New-Item -ItemType Directory -Path $binDir -Force | Out-Null
    $exe = Join-Path $binDir 'pbkilltest01.exe'
    Copy-Item -LiteralPath $pingSrc -Destination $exe -Force
    $proc = Start-Process -FilePath $exe -ArgumentList '-n', '60', '127.0.0.1' -PassThru -WindowStyle Hidden
    try {
        Start-Sleep -Milliseconds 700
        if ($proc.HasExited) {
            Write-Host 'skip test_cli_kill_cancel_and_yes: helper process exited early'
            return
        }

        # Cancel with "n" keeps the process alive and returns 1
        $r = Invoke-PBChild -Arguments @('kill', 'pbkilltest01') -StdinText "n`n" -TimeoutMs 30000
        Assert-Equal 1 $r.ExitCode 'cancel rc'
        Assert-Contains $r.StdOut 'Cancelled' 'cancel message'
        Assert-False $proc.HasExited 'process alive after cancel'

        # --yes terminates it
        $r = Invoke-PBChild -Arguments @('--yes', 'kill', 'pbkilltest01') -TimeoutMs 30000
        Assert-Equal 0 $r.ExitCode 'kill rc'
        Assert-Contains $r.StdOut 'Terminated process' 'kill message'
        Start-Sleep -Milliseconds 500
        Assert-True $proc.HasExited 'process terminated after --yes'
    } finally {
        if (-not $proc.HasExited) {
            try { $proc.Kill() } catch { }
        }
        $proc.Dispose()
    }
}

# ---------------------------------------------------------------------------
# Runner
# ---------------------------------------------------------------------------

$tests = Get-ChildItem -Path 'Function:' |
    Where-Object { $_.Name -like 'Test-*' -and $script:ScriptFunctions -notcontains $_.Name } |
    Sort-Object Name
try {
    foreach ($t in $tests) {
        $script:CurrentTest = $t.Name
        $script:TestsRun++
        $before = $script:TestsFailed
        try {
            & $t.Name
        } catch {
            Fail-Test "unhandled exception: $($_.Exception.Message)"
        }
        if ($script:TestsFailed -eq $before) {
            Write-Host "ok   $($t.Name)"
        } else {
            Write-Host "FAIL $($t.Name)"
        }
    }
} finally {
    Remove-Item -LiteralPath $WorkDir -Recurse -Force -ErrorAction SilentlyContinue
}

Write-Host ''
Write-Host ("{0} tests, {1} failed" -f $script:TestsRun, $script:TestsFailed)
if ($script:TestsFailed -gt 0) {
    exit 1
}
exit 0
