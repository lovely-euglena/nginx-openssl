param(
    [Parameter(Mandatory = $true)]
    [string]$Tag,

    [Parameter(Mandatory = $true)]
    [string]$OutputDirectory
)

$ErrorActionPreference = 'Stop'
if ($Tag -notmatch '^v\d+\.\d+\.\d+\.\d+$') {
    throw "Invalid Microsoft OpenSSH source tag: $Tag"
}

$workDirectory = Join-Path $env:RUNNER_TEMP "win32-openssh-$Tag"
$sourceDirectory = Join-Path $workDirectory 'source'
$vcpkgDirectory = Join-Path $workDirectory 'vcpkg'
$null = New-Item -ItemType Directory -Force -Path $workDirectory

git clone --depth 1 --branch $Tag https://github.com/PowerShell/openssh-portable.git $sourceDirectory
if ($LASTEXITCODE -ne 0) {
    throw "Could not check out Microsoft OpenSSH source tag $Tag"
}
git clone --depth 1 https://github.com/microsoft/vcpkg.git $vcpkgDirectory
if ($LASTEXITCODE -ne 0) {
    throw 'Could not check out vcpkg'
}

$installResult = & "$sourceDirectory/.github/tools/Install-VcpkgDependencies.ps1" `
    -Bootstrap -VcpkgRoot $vcpkgDirectory -Architecture x64 -Clean
if (-not $installResult.Success) {
    throw "Microsoft OpenSSH dependency installation failed: $($installResult.Message)"
}

$buildResult = & "$sourceDirectory/.github/tools/Start-OpenSSHBuild.ps1" `
    -Configuration Release -Architecture x64 -Clean
if (-not $buildResult.Success) {
    throw "Microsoft OpenSSH build failed: $($buildResult.Message)"
}

$buildDirectory = Join-Path $sourceDirectory 'bin/x64/Release'
if (-not (Test-Path -LiteralPath (Join-Path $buildDirectory 'ssh.exe'))) {
    throw "Microsoft OpenSSH build output is missing: $buildDirectory"
}

New-Item -ItemType Directory -Force -Path $OutputDirectory | Out-Null
Copy-Item -Path (Join-Path $buildDirectory '*') -Destination $OutputDirectory -Recurse -Force
Copy-Item -LiteralPath (Join-Path $sourceDirectory 'contrib/win32/openssh/NOTICE_for_release.txt') `
    -Destination $OutputDirectory -ErrorAction Stop
Set-Content -LiteralPath (Join-Path $OutputDirectory 'SOURCE_TAG') -Value $Tag -NoNewline
$sshVersion = & (Join-Path $OutputDirectory 'ssh.exe') -V 2>&1 | Out-String
if ($LASTEXITCODE -ne 0 -or $sshVersion -notmatch 'OpenSSH') {
    throw "Microsoft OpenSSH executable failed its version check: $sshVersion"
}
