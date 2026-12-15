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

.PARAMETER Uninstall
    Remove TeraCompressor instead of installing it.

.PARAMETER NoFfmpeg
    Skip checking/installing ffmpeg (assume it is already on PATH).
#>
[CmdletBinding()]
param(
    [switch]$Uninstall,
    [switch]$NoFfmpeg
)

$ErrorActionPreference = "Stop"
$Repo       = "xauusd25/TeraCompressor"
$Branch     = if ($env:TERA_BRANCH) { $env:TERA_BRANCH } else { "main" }
$InstallDir = Join-Path $env:LOCALAPPDATA "TeraCompressor"
$BinDir     = Join-Path $InstallDir "bin"

function Write-Ok   ($m) { Write-Host "  [+] $m" -ForegroundColor Green }
function Write-Info ($m) { Write-Host "  [*] $m" -ForegroundColor Cyan }
function Write-Warn ($m) { Write-Host "  [!] $m" -ForegroundColor Yellow }
function Write-Fail ($m) { Write-Host "`n  [x] $m`n" -ForegroundColor Red; exit 1 }

function Show-Banner {
    Write-Host ""
    Write-Host "   ████████╗███████╗██████╗  █████╗ " -ForegroundColor Cyan
    Write-Host "   ╚══██╔══╝██╔════╝██╔══██╗██╔══██╗" -ForegroundColor Cyan
    Write-Host "      ██║   █████╗  ██████╔╝███████║" -ForegroundColor Cyan
    Write-Host "      ██║   ██╔══╝  ██╔══██╗██╔══██║" -ForegroundColor Cyan
    Write-Host "      ██║   ███████╗██║  ██║██║  ██║" -ForegroundColor Cyan
    Write-Host "      ╚═╝   ╚══════╝╚═╝  ╚═╝╚═╝  ╚═╝" -ForegroundColor Cyan
    Write-Host ""
    Write-Host "            COMPRESSOR" -ForegroundColor White
    Write-Host ""
    Write-Host "  HEVC video compressor, powered by ffmpeg" -ForegroundColor DarkGray
    Write-Host "  github.com/$Repo" -ForegroundColor DarkGray
    Write-Host ""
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
        Write-Info "Installing ffmpeg via winget (this can take a minute)..."
        & winget install --id Gyan.FFmpeg -e --accept-source-agreements --accept-package-agreements | Out-Null
        return
    }
    if (Test-Command "choco") {
        Write-Info "Installing ffmpeg via choco..."
        & choco install ffmpeg -y | Out-Null
        return
    }
    Write-Warn "Neither winget nor choco is available - install ffmpeg manually:"
    Write-Host "      https://www.gyan.dev/ffmpeg/builds/ (download, unzip, add the bin\ folder to PATH)"
}

function Step-System {
    Write-Info "install dir   : $InstallDir"
    Write-Info "launcher dir  : $BinDir"

    $python = Get-Python
    if (-not $python) {
        Write-Fail "Python 3 was not found. Install it from https://python.org (check 'Add to PATH') and re-run this script."
    }
    Write-Info "python        : $python"
    $script:PythonCmd = $python

    if (-not $NoFfmpeg -and -not (Test-Command "ffmpeg")) {
        Write-Warn "ffmpeg not found on PATH."
        Install-Ffmpeg
    } else {
        Write-Ok "ffmpeg found"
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
        Write-Info "Downloading source ($Branch)..."
        Invoke-WebRequest -Uri $url -OutFile $zip -UseBasicParsing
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
        Write-Info "Added $BinDir to your user PATH (open a new terminal to pick it up)"
    } else {
        Write-Info "$BinDir already on PATH"
    }
}

function Step-Verify {
    $version = & cmd /c "`"$BinDir\tera.cmd`" --version" 2>&1
    if ($LASTEXITCODE -ne 0) { Write-Fail "tera --version failed:`n$version" }
    return $version
}

function Install-Tera {
    Show-Banner
    Write-Host "[1/5] Checking system" -ForegroundColor Cyan
    Step-System
    Write-Host "`n[2/5] Fetching source" -ForegroundColor Cyan
    Step-FetchSource
    Write-Ok "source copied to $InstallDir"
    Write-Host "`n[3/5] Installing launcher" -ForegroundColor Cyan
    Step-WriteLauncher
    Write-Ok "tera.cmd created"
    Write-Host "`n[4/5] Updating PATH" -ForegroundColor Cyan
    Step-Path
    Write-Host "`n[5/5] Verifying" -ForegroundColor Cyan
    $version = Step-Verify
    Write-Ok "$version"

    Write-Host ""
    Write-Host "  Usage" -ForegroundColor White
    Write-Host "    tera                          # interactive: asks for path, out dir, level"
    Write-Host "    tera -i clip.mp4 -l 1 -y      # Recommended, no prompts"
    Write-Host "    tera -i clip.mp4 -l 4 --crf 26 --preset fast --audio copy -y"
    Write-Host "    tera --help"
    Write-Host ""
    Write-Host "  Open a NEW terminal window so the PATH change takes effect." -ForegroundColor Yellow
    Write-Host ""
}

function Uninstall-Tera {
    Show-Banner
    if (Test-Path $InstallDir) { Remove-Item $InstallDir -Recurse -Force }
    $userPath = [Environment]::GetEnvironmentVariable("Path", "User")
    if ($userPath -like "*$BinDir*") {
        $parts = $userPath -split ";" | Where-Object { $_ -and $_ -ne $BinDir }
        [Environment]::SetEnvironmentVariable("Path", ($parts -join ";"), "User")
    }
    Write-Ok "TeraCompressor removed"
}

if ($Uninstall) { Uninstall-Tera } else { Install-Tera }
