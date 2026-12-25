# Windows PowerShell 5.1+. Probe only the selected absolute executable.
param([string] $Action, [string] $Cli)
$ErrorActionPreference = 'Stop'
$windowsHost = [IO.Path]::DirectorySeparatorChar -eq '\'
$explicit = $PSBoundParameters.ContainsKey('Cli')
$source = if ($explicit) { 'explicit' } else { 'config' }

function Write-Discovery($Response) {
    # Preserve pipeline capture even in a host without a console. Escape UTF-16
    # code units separately so supplementary characters round-trip as a pair.
    $json = $Response | ConvertTo-Json -Compress
    [regex]::Replace($json, '[^\x00-\x7f]', {
        param($match)
        '\u{0:x4}' -f [int][char]$match.Value
    })
}

function Stop-Discovery([string] $Code) {
    Write-Discovery ([ordered]@{ passed = $false; code = $Code; source = $source; action = $Action
                fallback = 'manual' })
    exit 2
}

function Test-Absolute($Path) {
    if ($Path -isnot [string] -or $Path -match '[\x00-\x1f\x7f]|(^|[/\\])\.\.([/\\]|$)') {
        return $false
    }
    if ($windowsHost) { return $Path -match '^[A-Za-z]:[/\\][^:]*$' }
    return $Path -match '^/[^/]'
}

function Read-Object([string] $Text, [string] $Failure) {
    if ($Text -notmatch '^\s*\{') { Stop-Discovery $Failure }
    try { return ConvertFrom-Json -InputObject $Text } catch { Stop-Discovery $Failure }
}

function Invoke-Probe([string] $Path) {
    $process = New-Object System.Diagnostics.Process
    try {
        $info = $process.StartInfo
        $info.FileName = $Path
        $info.WorkingDirectory = [IO.Path]::GetDirectoryName($Path)
        $info.Arguments = '--json capabilities'
        $info.UseShellExecute = $false
        $info.CreateNoWindow = $true
        $info.RedirectStandardInput = $true
        $info.RedirectStandardOutput = $true
        $info.RedirectStandardError = $true
        $info.StandardOutputEncoding = [Text.Encoding]::UTF8
        if (!$process.Start()) { Stop-Discovery 'probe_failed' }
        $process.StandardInput.Close()
        $output = $process.StandardOutput.ReadToEndAsync()
        $errors = $process.StandardError.ReadToEndAsync()
        if (!$process.WaitForExit(15000)) {
            $process.Kill()
            Stop-Discovery 'probe_failed'
        }
        if ($process.ExitCode -ne 0 -or !$output.Wait(1000) -or !$errors.Wait(1000)) {
            Stop-Discovery 'probe_failed'
        }
        return $output.Result
    } catch { Stop-Discovery 'probe_failed' }
    finally { $process.Dispose() }
}

if ($args.Count -or $Action -cnotmatch '^[a-z][a-z0-9_.]*\z' -or ($explicit -and !$Cli)) {
    Stop-Discovery 'invalid_arguments'
}
if (!$explicit) {
    $profileRoot = if ($windowsHost) { $env:USERPROFILE } else { $env:HOME }
    if (!(Test-Absolute $profileRoot)) { Stop-Discovery 'invalid_path' }
    $file = [IO.Path]::Combine($profileRoot, '.dst-wiki', 'config.json')
    $config = [PSCustomObject]@{}
    try {
        if (Test-Path -LiteralPath $file) {
            $config = Read-Object ([IO.File]::ReadAllText($file)) 'invalid_config'
        }
    } catch { Stop-Discovery 'invalid_config' }
    if ($config.PSObject.Properties.Name -contains 'toolbox_cli') {
        $configured = $config.toolbox_cli
        if (!(Test-Absolute $configured)) { Stop-Discovery 'invalid_path' }
        $Cli = $configured
    } else {
        $source = 'default'
        if (!(Test-Absolute $env:LOCALAPPDATA)) { Stop-Discovery 'invalid_path' }
        $Cli = $env:LOCALAPPDATA
        foreach ($part in 'dst-toolbox', 'current', 'dst-toolbox.exe') {
            $Cli = [IO.Path]::Combine($Cli, $part)
            try {
                if ([IO.File]::GetAttributes($Cli) -band [IO.FileAttributes]::ReparsePoint) {
                    Stop-Discovery 'invalid_path'
                }
            } catch { Stop-Discovery 'cli_missing' }
        }
    }
}
if (!(Test-Absolute $Cli) -or ($windowsHost -and $Cli -notmatch '\.exe\z')) {
    Stop-Discovery 'invalid_path'
}
if (![IO.File]::Exists($Cli)) { Stop-Discovery 'cli_missing' }
$text = Invoke-Probe $Cli
if ($text -notmatch '^[^\r\n]+(?:\r?\n)?\z') { Stop-Discovery 'invalid_report' }
$report = Read-Object $text 'invalid_report'
if ($report.command -isnot [string] -or $report.command -cne 'capabilities' -or
    $report.passed -isnot [bool] -or !$report.passed -or
    $report.code -isnot [string] -or $report.code -cne 'ok' -or
    ($report.report_version -isnot [int] -and $report.report_version -isnot [long]) -or
    $report.report_version -ne 1 -or $report.data.actions -isnot [array]) {
    Stop-Discovery 'invalid_report'
}
$version = $report.cli_version
if ($version -isnot [string] -or $version -notmatch '^[0-9]+\.[0-9]+\.[0-9]+\z' -or
    $version -match '^0+\.0*[0-5]\.') { Stop-Discovery 'incompatible_version' }
if ($report.data.actions -cnotcontains $Action) { Stop-Discovery 'action_unavailable' }
Write-Discovery ([ordered]@{ passed = $true; code = 'ok'; cli = $Cli; source = $source; action = $Action
            cli_version = $version; report_version = 1 })

exit 0
