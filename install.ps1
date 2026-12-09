<#
.SYNOPSIS
    PortPilot One-Step Installer for Windows (PowerShell).
.DESCRIPTION
    Installs PortPilot into an isolated virtual environment and exposes
    `portpilot` on the user PATH via %USERPROFILE%\.local\bin\portpilot.cmd.
.EXAMPLE
    .\install.ps1
    .\install.ps1 -Dev
    .\install.ps1 -Uninstall
#>

[CmdletBinding()]
param(
    [switch]$Dev,
    [switch]$Uninstall,
    [switch]$Help
)

$ErrorActionPreference = "Stop"

if ($Help) {
    Write-Host @"
Usage: .\install.ps1 [OPTIONS]

Install PortPilot directly after cloning on Windows.

Options:
  -Dev         Install editable package + dev tools into .\.venv
  -Uninstall   Remove PortPilot venv and CLI shim
  -Help        Show this help message
"@
    exit 0
}

$RepoRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
$DefaultVenvDir = Join-Path $env:LOCALAPPDATA "portpilot\venv"
$VenvDir = if ($Dev) { Join-Path $RepoRoot ".venv" } else { $DefaultVenvDir }
$ShimDir = Join-Path $env:USERPROFILE ".local\bin"
$ShimPath = Join-Path $ShimDir "portpilot.cmd"

if ($Uninstall) {
    Write-Host "Uninstalling PortPilot..."
    if (Test-Path $ShimPath) {
        Remove-Item -Force $ShimPath
        Write-Host "Removed $ShimPath"
    }
    foreach ($dir in @($DefaultVenvDir, (Join-Path $RepoRoot ".venv"))) {
        if (Test-Path $dir) {
            Remove-Item -Recurse -Force $dir
            Write-Host "Removed $dir"
        }
    }
    Write-Host "PortPilot uninstalled."
    exit 0
}

function Find-Python311Plus {
    $candidates = @(
        @("py", "-3.14"),
        @("py", "-3.13"),
        @("py", "-3.12"),
        @("py", "-3.11"),
        @("py", "-3"),
        @("python3"),
        @("python")
    )

    foreach ($cmd in $candidates) {
        $exe = $cmd[0]
        $extraArgs = if ($cmd.Length -gt 1) { $cmd[1..($cmd.Length - 1)] } else { @() }
        if (-not (Get-Command $exe -ErrorAction SilentlyContinue)) {
            continue
        }
        try {
            $verOutput = & $exe @extraArgs -c "import sys; print(f'{sys.version_info.major}.{sys.version_info.minor}')" 2>$null
            if ($LASTEXITCODE -eq 0 -and $verOutput) {
                $parts = $verOutput.Trim().Split(".")
                $major = [int]$parts[0]
                $minor = [int]$parts[1]
                if ($major -gt 3 -or ($major -eq 3 -and $minor -ge 11)) {
                    return @{ Exe = $exe; Args = $extraArgs; Version = $verOutput.Trim() }
                }
            }
        } catch {
            continue
        }
    }
    return $null
}

Write-Host "=========================================================="
Write-Host "  PortPilot: Windows Installer"
Write-Host "=========================================================="

$py = Find-Python311Plus
if (-not $py) {
    Write-Error "Python 3.11 or newer is required. Install Python from https://www.python.org/downloads/ (or 'winget install Python.Python.3.12') and re-run."
    exit 1
}

Write-Host "[1/4] Using Python $($py.Version) ($($py.Exe) $($py.Args -join ' '))"

Write-Host "[2/4] Creating isolated virtual environment at $VenvDir..."
$VenvParent = Split-Path -Parent $VenvDir
if (-not (Test-Path $VenvParent)) {
    New-Item -ItemType Directory -Path $VenvParent -Force | Out-Null
}
$VenvPython = Join-Path $VenvDir "Scripts\python.exe"
if (-not (Test-Path $VenvPython)) {
    & $py.Exe @($py.Args) -m venv $VenvDir
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
}

Write-Host "[3/4] Installing PortPilot..."
& $VenvPython -m pip install --upgrade pip --quiet
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

if ($Dev) {
    & $VenvPython -m pip install --no-cache-dir -e "$RepoRoot[dev]"
} else {
    & $VenvPython -m pip install --no-cache-dir $RepoRoot
}
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

Write-Host "[4/4] Linking portpilot CLI..."
if (-not (Test-Path $ShimDir)) {
    New-Item -ItemType Directory -Path $ShimDir -Force | Out-Null
}
$TargetExe = Join-Path $VenvDir "Scripts\portpilot.exe"
$ShimContent = "@echo off`r`n""$TargetExe"" %*`r`n"
Set-Content -Path $ShimPath -Value $ShimContent -Encoding ASCII

$UserPath = [Environment]::GetEnvironmentVariable("Path", "User")
$PathEntries = if ($UserPath) { $UserPath.Split(";") | Where-Object { $_ -ne "" } } else { @() }
if ($PathEntries -notcontains $ShimDir) {
    $NewUserPath = (($PathEntries + $ShimDir) -join ";")
    [Environment]::SetEnvironmentVariable("Path", $NewUserPath, "User")
    $env:Path = "$ShimDir;$env:Path"
    Write-Host "Added $ShimDir to User PATH."
} elseif (($env:Path.Split(";")) -notcontains $ShimDir) {
    $env:Path = "$ShimDir;$env:Path"
}

$VersionOut = & $TargetExe --version
Write-Host ""
Write-Host "Verified: $VersionOut"
Write-Host "=========================================================="
Write-Host "  PortPilot installed successfully!"
Write-Host "  CLI shim : $ShimPath"
Write-Host ""
Write-Host "  Quick start (open a new terminal if 'portpilot' is not recognized yet):"
Write-Host "    portpilot check"
Write-Host "    portpilot check --all"
Write-Host "    portpilot doctor"
Write-Host "    portpilot inspect 5432"
Write-Host "    portpilot stop 8000 --dry-run"
Write-Host "  (Run PowerShell/Terminal as Administrator to view system-service PIDs)"
Write-Host "=========================================================="
