<#
.SYNOPSIS
    Builds TeleVault release artifacts without packers/UPX, stages the unpacked
    release bundle, and signs TeleVault.exe, core_rust.dll, and ElevateWorker.exe
    with a local trusted self-signed Authenticode certificate.
#>
[CmdletBinding()]
param(
    [string]$CertSubject = "CN=TeleVault Local Dev Signing",
    [string]$InstallDir = "C:\Program Files\TeleVault",
    [switch]$SkipRebuild
)

$ErrorActionPreference = "Stop"
$Root = Split-Path -Parent $PSScriptRoot
$DistDir = Join-Path $Root "dist\TeleVault"

if (-not $SkipRebuild) {
    Write-Host "==> [1/4] Building core_rust (release, no packers)..." -ForegroundColor Cyan
    Push-Location (Join-Path $Root "core_rust")
    try {
        cargo build --release
        if ($LASTEXITCODE -ne 0) { throw "cargo build --release failed" }
    } finally {
        Pop-Location
    }

    Write-Host "==> [2/4] Publishing ElevateWorker.exe (.NET 8 self-contained win-x64, unpacked)..." -ForegroundColor Cyan
    Push-Location (Join-Path $Root "win_helper_cs")
    try {
        dotnet publish ElevateWorker.csproj -c Release -r win-x64 --self-contained true -o (Join-Path $Root "win_helper_cs\bin\publish")
        if ($LASTEXITCODE -ne 0) { throw "dotnet publish failed" }
    } finally {
        Pop-Location
    }

    Write-Host "==> [3/4] Building ui_flutter (Windows Release)..." -ForegroundColor Cyan
    $CmakeBuildDir = Join-Path $Root "ui_flutter\build\windows\x64"
    $Vcvars = "C:\Program Files (x86)\Microsoft Visual Studio\2022\BuildTools\VC\Auxiliary\Build\vcvars64.bat"
    $CmakeExe = "C:\Program Files\CMake\bin\cmake.exe"

    Push-Location (Join-Path $Root "ui_flutter")
    try {
        flutter build windows --release 2>$null
        $flutterOk = ($LASTEXITCODE -eq 0)
    } finally {
        Pop-Location
    }

    if (-not $flutterOk) {
        Write-Host "    flutter build blocked by vswhere; using standalone CMake + vcvars64.bat..." -ForegroundColor Yellow
        if (-not (Test-Path (Join-Path $CmakeBuildDir "CMakeCache.txt"))) {
            cmd /c "`"$Vcvars`" && `"$CmakeExe`" -S `"$Root\ui_flutter\windows`" -B `"$CmakeBuildDir`" -G `"NMake Makefiles`" -DCMAKE_BUILD_TYPE=Release -DFLUTTER_TARGET_PLATFORM=windows-x64"
            if ($LASTEXITCODE -ne 0) { throw "CMake configure failed" }
        }
        $AngleDir = Join-Path $CmakeBuildDir "ANGLE"
        $LibmpvDir = Join-Path $CmakeBuildDir "libmpv"
        if ((Test-Path (Join-Path $CmakeBuildDir "ANGLE.7z")) -and -not (Test-Path (Join-Path $AngleDir "include\EGL\egl.h"))) {
            New-Item -ItemType Directory -Force -Path $AngleDir | Out-Null
            Push-Location $AngleDir
            & $CmakeExe -E tar xzf (Join-Path $CmakeBuildDir "ANGLE.7z")
            Pop-Location
        }
        $MpvArchive = Get-ChildItem $CmakeBuildDir -Filter "mpv-dev-*.7z" | Select-Object -First 1
        if ($MpvArchive -and -not (Test-Path (Join-Path $LibmpvDir "include\client.h"))) {
            New-Item -ItemType Directory -Force -Path $LibmpvDir | Out-Null
            Push-Location $LibmpvDir
            & $CmakeExe -E tar xzf $MpvArchive.FullName
            Pop-Location
            if (Test-Path (Join-Path $LibmpvDir "include\mpv")) {
                Copy-Item (Join-Path $LibmpvDir "include\mpv\*.h") (Join-Path $LibmpvDir "include\") -Force
            }
        }
        cmd /c "`"$Vcvars`" && `"$CmakeExe`" --build `"$CmakeBuildDir`" --target install"
        if ($LASTEXITCODE -ne 0) { throw "CMake install build failed" }
    }
}

$RunnerCandidates = @(
    (Join-Path $Root "ui_flutter\build\windows\x64\runner\Release"),
    (Join-Path $Root "ui_flutter\build\windows\x64\runner")
)
$RunnerDir = $RunnerCandidates | Where-Object { Test-Path (Join-Path $_ "TeleVault.exe") } | Select-Object -First 1
if (-not $RunnerDir) {
    throw "TeleVault.exe not found in runner build directories."
}

New-Item -ItemType Directory -Force -Path $DistDir | Out-Null
Copy-Item -Path "$RunnerDir\*" -Destination $DistDir -Recurse -Force
Copy-Item -Path (Join-Path $Root "core_rust\target\release\core_rust.dll") -Destination $DistDir -Force
Copy-Item -Path (Join-Path $Root "win_helper_cs\bin\publish\*") -Destination $DistDir -Recurse -Force

Write-Host "==> [4/4] Signing binaries with local self-signed Authenticode certificate..." -ForegroundColor Cyan
$Cert = Get-ChildItem Cert:\CurrentUser\My -CodeSigningCert |
    Where-Object { $_.Subject -eq $CertSubject -and $_.NotAfter -gt (Get-Date).AddDays(7) } |
    Select-Object -First 1

$CerPath = Join-Path $Root "dist\TeleVaultLocalSigning.cer"
if (-not $Cert) {
    $Cert = New-SelfSignedCertificate `
        -Type CodeSigningCert `
        -Subject $CertSubject `
        -CertStoreLocation "Cert:\CurrentUser\My" `
        -NotAfter (Get-Date).AddYears(3)
}
Export-Certificate -Cert $Cert -FilePath $CerPath -Force | Out-Null

$IsAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if ($IsAdmin) {
    Import-Certificate -FilePath $CerPath -CertStoreLocation "Cert:\LocalMachine\Root" | Out-Null
}

$Targets = @("TeleVault.exe", "core_rust.dll", "ElevateWorker.exe") |
    ForEach-Object { Join-Path $DistDir $_ } |
    Where-Object { Test-Path $_ }

foreach ($File in $Targets) {
    $Sig = Set-AuthenticodeSignature -FilePath $File -Certificate $Cert -HashAlgorithm SHA256
    Write-Host "Signed $(Split-Path -Leaf $File): $($Sig.Status) ($($Sig.SignerCertificate.Thumbprint))"
}

if ($InstallDir) {
    try {
        New-Item -ItemType Directory -Force -Path $InstallDir -ErrorAction Stop | Out-Null
        Copy-Item -Path "$DistDir\*" -Destination $InstallDir -Recurse -Force -ErrorAction Stop
        Write-Host "==> Staged signed release bundle into: $InstallDir" -ForegroundColor Green
    } catch {
        Write-Warning "Could not write to '$InstallDir' without Administrator elevation."
        Write-Host "Signed bundle ready at: $DistDir" -ForegroundColor Yellow
        Write-Host "Run this in an elevated PowerShell window to install to Program Files and trust the cert machine-wide:" -ForegroundColor Yellow
        Write-Host "  New-Item -ItemType Directory -Force -Path '$InstallDir' | Out-Null; Copy-Item '$DistDir\*' '$InstallDir\' -Recurse -Force; Import-Certificate -FilePath '$Root\dist\TeleVaultLocalSigning.cer' -CertStoreLocation 'Cert:\LocalMachine\Root' | Out-Null"
    }
}
