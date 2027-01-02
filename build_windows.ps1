param(
    [Parameter(Mandatory = $true)]
    [string]$NginxVersion,

    [Parameter(Mandatory = $true)]
    [string]$OpenSSLVersion,

    [Parameter(Mandatory = $true)]
    [ValidateSet('windows-10', 'windows-11')]
    [string]$BuildTarget
)

$ErrorActionPreference = 'Stop'
if ($NginxVersion -notmatch '^\d+\.\d+\.\d+([A-Za-z0-9.-]*)?$' -or
    $OpenSSLVersion -notmatch '^\d+\.\d+\.\d+([A-Za-z0-9.-]*)?$') {
    throw 'Invalid nginx or OpenSSL version'
}

$targetDirectory = Join-Path $env:GITHUB_WORKSPACE "dist/$BuildTarget"
$sourceDirectory = Join-Path $targetDirectory '.sources'
$nginxDirectory = Join-Path $sourceDirectory "nginx-$NginxVersion"
$opensslDirectory = Join-Path $sourceDirectory "openssl-$OpenSSLVersion"
$dependenciesFile = Join-Path $sourceDirectory 'windows-dependencies.env'
$nativeDirectory = Join-Path $targetDirectory 'native'
$opensslInstall = Join-Path $nativeDirectory "openssl-$OpenSSLVersion"
$opensslSslDirectory = Join-Path $opensslInstall 'ssl'
$cygwin = 'C:\cygwin\bin'
$msys2 = 'C:\msys64\usr\bin'
$env:PATH = "$msys2;$cygwin;$env:PATH"
$env:CL = '/MP'
$env:MSYSTEM = 'MINGW64'

foreach ($requiredPath in @($nginxDirectory, $opensslDirectory, $dependenciesFile)) {
    if (-not (Test-Path -LiteralPath $requiredPath)) {
        throw "Expected verified source or build metadata is missing: $requiredPath"
    }
}

$dependencies = @{}
Get-Content -LiteralPath $dependenciesFile | ForEach-Object {
    if ($_ -match '^([^=]+)=(.*)$') {
        $dependencies[$matches[1]] = $matches[2]
    }
}
foreach ($key in @('OPENSSL_DIR', 'PCRE_DIR', 'ZLIB_DIR', 'OBJS_DIR')) {
    if (-not $dependencies.ContainsKey($key)) {
        throw "Missing nginx Windows dependency setting: $key"
    }
}
$dependencyDirectory = Join-Path $nginxDirectory "$($dependencies['OBJS_DIR'])/lib"
foreach ($dependency in @($dependencies['OPENSSL_DIR'], $dependencies['PCRE_DIR'], $dependencies['ZLIB_DIR'])) {
    if (-not (Test-Path -LiteralPath (Join-Path $dependencyDirectory $dependency))) {
        throw "nginx source dependency was not prepared: $dependency"
    }
}

$vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio/Installer/vswhere.exe'
$vsInstall = & $vswhere -latest -products '*' -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
if ($LASTEXITCODE -ne 0 -or -not $vsInstall) {
    throw 'Could not find the Visual Studio C++ build tools'
}
$vsDevCmd = Join-Path $vsInstall 'Common7/Tools/VsDevCmd.bat'
$environmentFile = Join-Path $env:RUNNER_TEMP 'load-msvc-environment.cmd'
@"
@echo off
call "$vsDevCmd" -arch=x64 -host_arch=x64 >nul
if errorlevel 1 exit /b %errorlevel%
set
"@ | Set-Content -LiteralPath $environmentFile -Encoding Ascii
$environmentLines = & $env:ComSpec /d /c $environmentFile
if ($LASTEXITCODE -ne 0) {
    throw 'Could not initialize the MSVC build environment'
}
foreach ($line in $environmentLines) {
    if ($line -match '^([^=]+)=(.*)$') {
        [Environment]::SetEnvironmentVariable($matches[1], $matches[2], 'Process')
    }
}
if (-not (Get-Command nmake -ErrorAction SilentlyContinue)) {
    throw 'MSVC nmake must be available on PATH'
}
$nativePerl = where.exe perl |
    Where-Object { $_ -notmatch '(?i)\\(cygwin|msys64|git\\usr)\\' } |
    Select-Object -First 1
if (-not $nativePerl) {
    throw 'A native Windows Perl installation is required for OpenSSL'
}

if (Test-Path -LiteralPath $nativeDirectory) {
    Remove-Item -LiteralPath $nativeDirectory -Recurse -Force
}
New-Item -ItemType Directory -Force -Path $nativeDirectory | Out-Null
Write-Host "Building OpenSSL $OpenSSLVersion for native Windows"
Push-Location $opensslDirectory
try {
    & $nativePerl Configure VC-WIN64A "--prefix=$opensslInstall" "--openssldir=$opensslSslDirectory" shared
    if ($LASTEXITCODE -ne 0) { throw 'OpenSSL configuration failed' }
    & nmake
    if ($LASTEXITCODE -ne 0) { throw 'OpenSSL compilation failed' }
    & nmake install_sw
    if ($LASTEXITCODE -ne 0) { throw 'OpenSSL installation failed' }
} finally {
    Pop-Location
}

$opensslExecutable = Join-Path $opensslInstall 'bin/openssl.exe'
if (-not (Test-Path -LiteralPath $opensslExecutable)) {
    throw "OpenSSL executable was not installed: $opensslExecutable"
}
$env:PATH = "$(Join-Path $opensslInstall 'bin');$(Join-Path $opensslInstall 'lib');$env:PATH"
$opensslOutput = & $opensslExecutable version 2>&1 | Out-String
if ($LASTEXITCODE -ne 0 -or $opensslOutput -notmatch "^OpenSSL $([regex]::Escape($OpenSSLVersion)) ") {
    throw "Unexpected native OpenSSL version: $opensslOutput"
}

Write-Host "Configuring nginx $NginxVersion with MSVC"
$nginxPosix = & "$cygwin\cygpath.exe" -u $nginxDirectory
if ($LASTEXITCODE -ne 0) { throw 'Could not convert nginx source path for Cygwin make' }
$bash = Join-Path $msys2 'bash.exe'
$configureCommand = "cd '$nginxPosix' && make -f misc/GNUmakefile win32 CC=cl OBJS=$($dependencies['OBJS_DIR']) OPENSSL=openssl-$OpenSSLVersion"
& $bash --noprofile --norc -c $configureCommand
if ($LASTEXITCODE -ne 0) {
    throw 'nginx MSVC configuration failed'
}

Push-Location $nginxDirectory
try {
    & nmake -f "$($dependencies['OBJS_DIR'])\Makefile"
    if ($LASTEXITCODE -ne 0) { throw 'nginx compilation failed' }
} finally {
    Pop-Location
}

$nginxExecutable = Join-Path $nginxDirectory "$($dependencies['OBJS_DIR'])/nginx.exe"
if (-not (Test-Path -LiteralPath $nginxExecutable)) {
    throw "nginx executable was not built: $nginxExecutable"
}
$nginxVersionOutput = & $nginxExecutable -V 2>&1 | Out-String
if ($LASTEXITCODE -ne 0 -or $nginxVersionOutput -notmatch "nginx/$([regex]::Escape($NginxVersion))") {
    throw "Unexpected nginx build output: $nginxVersionOutput"
}
if ($nginxVersionOutput -notmatch '--with-http_ssl_module' -or
    $nginxVersionOutput -notmatch "--with-openssl=.+openssl-$([regex]::Escape($OpenSSLVersion))") {
    throw 'nginx was not configured with the requested OpenSSL TLS module and source'
}

Copy-Item -LiteralPath $nginxExecutable -Destination (Join-Path $nativeDirectory 'nginx.exe') -Force
