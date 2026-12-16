<#
.SYNOPSIS
    TeraCompressor installer for Windows.

.DESCRIPTION
    Installs the TeraCompressor CLI ("tera") for the current user: no admin
    rights needed. Copies the Python package to
    %LOCALAPPDATA%\TeraCompressor and creates a "tera.cmd" launcher on PATH.

.EXAMPLE
    irm https://raw.githubusercontent.com/xauusd25/TeraCompressor/main/install.ps1 | iex

.EXAMPLE
    ./install.ps1 -Uninstall

.PARAMETER Update
    Update TeraCompressor.

.PARAMETER Uninstall
    Remove TeraCompressor instead of installing it.

.PARAMETER NoFfmpeg
    Skip checking/installing ffmpeg (assume it is already on PATH).
#>
[CmdletBinding()]
param(
    [switch]$Uninstall,
    [switch]$Update,
    [switch]$NoFfmpeg
)

$ErrorActionPreference = "Stop"
$Repo       = "xauusd25/TeraCompressor"
$Branch     = if ($env:TERA_BRANCH) { $env:TERA_BRANCH } else { "main" }
$InstallDir = Join-Path $env:LOCALAPPDATA "TeraCompressor"
$BinDir     = Join-Path $InstallDir "bin"

$script:Step = 0
$script:TotalSteps = 5

function Clear-Terminal {
    if ([Console]::IsOutputRedirected) { return }
    if ($env:WT_SESSION) {
        $esc = [char]27
        [Console]::Write("${esc}[3J${esc}[2J${esc}[H")
    } else {
        Clear-Host
    }
}

function Write-Warn ($m) { Write-Host "Warning: $m" }
function Write-Fail ($m) { Write-Host "Error: $m"; exit 1 }

function Show-Banner {
    Write-Host "████████╗███████╗██████╗  █████╗"
    Write-Host "╚══██╔══╝██╔════╝██╔══██╗██╔══██╗"
    Write-Host "   ██║   █████╗  ██████╔╝███████║"
    Write-Host "   ██║   ██╔══╝  ██╔══██╗██╔══██║"
    Write-Host "   ██║   ███████╗██║  ██║██║  ██║"
    Write-Host "   ╚══╝   ╚══════╝╚═╝  ╚═╝╚═╝  ╚═╝"
    Write-Host "TeraCompressor installer"
    Write-Host ""
}

function Invoke-InstallerStep ($label, [scriptblock]$action) {
    $script:Step++
    $before = [math]::Floor(($script:Step - 1) * 100 / $script:TotalSteps)
    $after = [math]::Floor($script:Step * 100 / $script:TotalSteps)
    try {
        Write-Progress -Activity "Installing TeraCompressor" -Status $label -PercentComplete $before
        $result = & $action
        Write-Progress -Activity "Installing TeraCompressor" -Status $label -PercentComplete $after
        return $result
    } catch {
        Write-Progress -Activity "Installing TeraCompressor" -Completed
        throw
    }
}

function Test-Command($name) {
    return [bool](Get-Command $name -ErrorAction SilentlyContinue)
}

function Get-Python {
    foreach ($cand in @("python", "python3", "py")) {
        if (Test-Command $cand) {
            try {
                $v = & $cand --version 2>&1
                if ($v -match "Python 3") { return $cand }
            } catch {}
        }
    }
    return $null
}

function Install-Ffmpeg {
    if (Test-Command "winget") {
        & winget install --id Gyan.FFmpeg -e --accept-source-agreements --accept-package-agreements *> $null
        if ($LASTEXITCODE -ne 0) { throw "winget could not install ffmpeg (exit code $LASTEXITCODE)" }
        return
    }
    if (Test-Command "choco") {
        & choco install ffmpeg -y *> $null
        if ($LASTEXITCODE -ne 0) { throw "choco could not install ffmpeg (exit code $LASTEXITCODE)" }
        return
    }
    $script:NeedFfmpegManual = $true
}

function Step-System {
    $python = Get-Python
    if (-not $python) {
        Write-Fail "Python 3 was not found. Install it from https://python.org (check 'Add to PATH') and re-run this script."
    }
    $script:PythonCmd = $python

    if (-not $NoFfmpeg -and -not (Test-Command "ffmpeg")) {
        Install-Ffmpeg
    }
}

function Step-FetchSource {
    $tmp = Join-Path $env:TEMP ("tera-src-" + [guid]::NewGuid())
    New-Item -ItemType Directory -Path $tmp | Out-Null

    $localPkg = Join-Path $PSScriptRoot "tera_compressor\__init__.py"
    if (Test-Path $localPkg) {
        Copy-Item (Join-Path $PSScriptRoot "tera_compressor") $tmp -Recurse
    } else {
        $url = "https://github.com/$Repo/archive/refs/heads/$Branch.zip"
        $zip = Join-Path $tmp "src.zip"
        $oldProgressPreference = $ProgressPreference
        $ProgressPreference = "SilentlyContinue"
        try {
            Invoke-WebRequest -Uri $url -OutFile $zip -UseBasicParsing
        } finally {
            $ProgressPreference = $oldProgressPreference
        }
        Expand-Archive -Path $zip -DestinationPath $tmp -Force
        $extracted = Get-ChildItem $tmp -Directory | Where-Object { $_.Name -like "TeraCompressor-*" } | Select-Object -First 1
        Copy-Item (Join-Path $extracted.FullName "tera_compressor") $tmp -Recurse
    }

    if (-not (Test-Path (Join-Path $tmp "tera_compressor\__init__.py"))) {
        Write-Fail "downloaded archive has an unexpected layout"
    }
    if (Test-Path $InstallDir) { Remove-Item $InstallDir -Recurse -Force }
    New-Item -ItemType Directory -Path $InstallDir | Out-Null
    Copy-Item (Join-Path $tmp "tera_compressor") $InstallDir -Recurse
    Get-ChildItem -Path $InstallDir -Recurse -Filter "__pycache__" -Directory |
        ForEach-Object { Remove-Item $_.FullName -Recurse -Force }
    Remove-Item $tmp -Recurse -Force
}

function Step-WriteLauncher {
    New-Item -ItemType Directory -Path $BinDir -Force | Out-Null
    $launcher = @"
@echo off
set "PYTHONPATH=$InstallDir;%PYTHONPATH%"
"$PythonCmd" -m tera_compressor %*
"@
    Set-Content -Path (Join-Path $BinDir "tera.cmd") -Value $launcher -Encoding ASCII
}

function Step-Path {
    $userPath = [Environment]::GetEnvironmentVariable("Path", "User")
    if ($userPath -notlike "*$BinDir*") {
        [Environment]::SetEnvironmentVariable("Path", "$userPath;$BinDir", "User")
        $env:Path = "$env:Path;$BinDir"
    }
}

function Step-Verify {
    $version = & cmd /c "`"$BinDir\tera.cmd`" --version" 2>&1
    if ($LASTEXITCODE -ne 0) { Write-Fail "tera --version failed:`n$version" }
    return $version
}

function Install-Tera {
    Clear-Terminal
    Show-Banner
    $script:Step = 0
    $script:NeedFfmpegManual = $false

    Invoke-InstallerStep "Checking system" { Step-System } | Out-Null
    Invoke-InstallerStep "Downloading source" { Step-FetchSource } | Out-Null
    Invoke-InstallerStep "Creating the tera command" { Step-WriteLauncher } | Out-Null
    Invoke-InstallerStep "Updating PATH" { Step-Path } | Out-Null
    $version = Invoke-InstallerStep "Verifying installation" { Step-Verify }
    Write-Progress -Activity "Installing TeraCompressor" -Completed

    Write-Host ""
    Write-Host "Platform: Windows"
    Write-Host "Install directory: $InstallDir"
    Write-Host "Command directory: $BinDir"
    Write-Host "TeraCompressor installed ($version)"
    if ($script:NeedFfmpegManual) {
        Write-Warn "Neither winget nor choco is available. Install ffmpeg manually:"
        Write-Host "  https://www.gyan.dev/ffmpeg/builds/ (download, unzip, add the bin folder to PATH)"
    }
    Write-Host ""
    Write-Host "Usage:"
    Write-Host "  tera                          # interactive"
    Write-Host "  tera -i clip.mp4 -l 1 -y      # recommended settings"
    Write-Host "  tera -i clip.mp4 -l 4 --crf 26 --preset fast --audio copy -y"
    Write-Host "  tera --help"
    Write-Host ""
    Write-Host "Open a new terminal window so the PATH change takes effect."
}

function Uninstall-Tera {
    Clear-Terminal
    Show-Banner
    if (Test-Path $InstallDir) { Remove-Item $InstallDir -Recurse -Force }
    $userPath = [Environment]::GetEnvironmentVariable("Path", "User")
    if ($userPath -like "*$BinDir*") {
        $parts = $userPath -split ";" | Where-Object { $_ -and $_ -ne $BinDir }
        [Environment]::SetEnvironmentVariable("Path", ($parts -join ";"), "User")
    }
    Write-Host "TeraCompressor removed."
}

if (-not $Uninstall -and -not $Update -and (Test-Path (Join-Path $BinDir "tera.cmd"))) {
    Write-Host "TeraCompressor is already installed."
    $choice = Read-Host "Choose an action: [1] Update  [2] Uninstall  [3] Exit"
    switch ($choice) {
        '2' { $Uninstall = $true }
        '3' { return }
        default { $Update = $true }
    }
}

if ($Uninstall) { Uninstall-Tera } else { Install-Tera }

