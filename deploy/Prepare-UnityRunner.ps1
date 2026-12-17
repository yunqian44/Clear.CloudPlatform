# Default: local checks only. Run with -Register under the licensed Unity user's account
# to register one offline, single-job runner. No background service is installed.
[CmdletBinding()]
param(
    [switch]$Register,
    [string]$RunnerDirectory = (Join-Path $env:LOCALAPPDATA 'ARInspect\actions-runner')
)

$ErrorActionPreference = 'Stop'
$repository = 'yunqian44/ARInspect'

# The runner invokes this file before any job step. Reject other workflows even if
# their jobs also match the default self-hosted Windows labels.
if ($env:GITHUB_ACTIONS -eq 'true') {
    $allowed = @("$repository/.github/workflows/ci.yml@refs/heads/main",
                 "$repository/.github/workflows/mobile-release.yml@refs/heads/main")
    if ($env:GITHUB_REPOSITORY -ne $repository -or $env:GITHUB_EVENT_NAME -ne 'push' -or
        $env:GITHUB_REF -ne 'refs/heads/main' -or $env:GITHUB_JOB -ne 'unity' -or
        $env:GITHUB_WORKFLOW_REF -notin $allowed) {
        throw 'Only the ARInspect main-branch Unity release job is allowed.'
    }
    return
}

$editor = Join-Path $env:ProgramFiles 'Unity\Hub\Editor\6000.3.28f1\Editor'
$modules = Join-Path $editor 'Data\PlaybackEngines'
$android = Join-Path $modules 'AndroidPlayer'
$sdk = $env:ANDROID_HOME
if (-not $sdk) { $sdk = $env:ANDROID_SDK_ROOT }
if (-not $sdk) { $sdk = Join-Path $android 'SDK' }
$keytool = Join-Path $android 'OpenJDK\bin\keytool.exe'
$missing = [System.Collections.Generic.List[string]]::new()

foreach ($path in @(
    (Join-Path $editor 'Unity.exe'),
    (Join-Path $modules 'iOSSupport'),
    (Join-Path $android 'NDK\source.properties'),
    (Join-Path $sdk 'build-tools\36.0.0\aapt.exe'),
    (Join-Path $sdk 'build-tools\36.0.0\apksigner.bat'),
    (Join-Path $sdk 'cmake\3.22.1\bin\cmake.exe'),
    $keytool
)) {
    if (-not (Test-Path -LiteralPath $path)) { $missing.Add($path) }
}
foreach ($command in 'git.exe', 'git-lfs.exe', 'powershell.exe') {
    if (-not (Get-Command $command -ErrorAction SilentlyContinue)) { $missing.Add($command) }
}
foreach ($key in 'ANDROID_KEYSTORE_PATH', 'ANDROID_KEYSTORE_PASS', 'ANDROID_KEY_ALIAS', 'ANDROID_KEY_ALIAS_PASS') {
    if (-not [Environment]::GetEnvironmentVariable($key)) { $missing.Add($key) }
}
if ($env:ANDROID_KEYSTORE_PATH -and -not (Test-Path -LiteralPath $env:ANDROID_KEYSTORE_PATH -PathType Leaf)) {
    $missing.Add('Android keystore file')
}
$drive = [IO.DriveInfo]::new([IO.Path]::GetPathRoot([IO.Path]::GetFullPath($RunnerDirectory)))
Write-Output ('Runner drive free space: {0:N1} GiB' -f ($drive.AvailableFreeSpace / 1GB))
if ($missing.Count) { throw "Prerequisites missing: $($missing -join ', ')" }

# The 1.8 APK can only be upgraded in place with the same signing certificate.
$fingerprint = 'c54051c2379e5c057f0a5500865d301ca5b854eadd20e9dbcecf5bdf247c0db1'
$cert = & $keytool '-J-Duser.language=en' -list -v -keystore $env:ANDROID_KEYSTORE_PATH `
    '-storepass:env' ANDROID_KEYSTORE_PASS -alias $env:ANDROID_KEY_ALIAS 2>$null
$details = $cert -join ' '
if ($LASTEXITCODE -ne 0 -or $details -notmatch 'PrivateKeyEntry' -or
    $details.Replace(':', '') -notmatch $fingerprint) {
    throw 'The configured private-key entry must match the ARInspect 1.8 signing certificate.'
}
Write-Output 'Unity modules and Android signing certificate verified.'
if (-not $Register) { return }

if (Test-Path -LiteralPath (Join-Path $RunnerDirectory '.runner')) {
    throw 'This folder is already registered. Check its status in the ARInspect repository settings.'
}
if ((Test-Path -LiteralPath $RunnerDirectory) -and (Get-ChildItem -Force -LiteralPath $RunnerDirectory)) {
    throw 'Select an empty runner directory.'
}

# Use an existing authenticated GitHub session. Never echo credentials or put a
# registration token in the command line. Fetch the exact package from GitHub.
$access = $env:GH_TOKEN
if (-not $access) {
    $auth = "protocol=https`nhost=github.com`npath=$repository.git`n`n" |
        git -c credential.interactive=false credential fill
    $access = ($auth | Where-Object { $_ -like 'password=*' }) -replace '^password=', ''
    $auth = $null
}
if (-not $access) { throw 'Sign in to GitHub with repository admin access first.' }
$headers = @{ Authorization = "Bearer $access"; Accept = 'application/vnd.github+json' }
$api = "https://api.github.com/repos/$repository"
$repo = Invoke-RestMethod -Uri $api -Headers $headers
if (-not $repo.private -or -not $repo.permissions.admin -or $repo.full_name -ne $repository) {
    throw 'Registration requires admin access to the private ARInspect repository.'
}
$name = "arinspect-unity-$env:COMPUTERNAME"
$runners = Invoke-RestMethod -Uri "$api/actions/runners?per_page=100" -Headers $headers
if ($runners.runners.name -contains $name) { throw 'This computer is already registered.' }
$downloads = Invoke-RestMethod -Uri "$api/actions/runners/downloads" -Headers $headers
$package = @($downloads | Where-Object { $_.os -eq 'win' -and $_.architecture -eq 'x64' })
if ($package.Count -ne 1 -or $package[0].sha256_checksum -notmatch '^[a-f0-9]{64}$' -or
    $package[0].download_url -notmatch '^https://github\.com/actions/runner/releases/download/v[0-9.]+/actions-runner-win-x64-[0-9.]+\.zip$') {
    throw 'GitHub did not provide a verifiable Windows x64 Actions runner.'
}
$zip = Join-Path ([IO.Path]::GetTempPath()) ("arinspect-" + [guid]::NewGuid() + '.zip')
try {
    Invoke-WebRequest -UseBasicParsing -Uri $package[0].download_url -OutFile $zip
    if ((Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash -ne $package[0].sha256_checksum) {
        throw 'The GitHub Actions runner archive failed SHA-256 verification.'
    }
    Expand-Archive -LiteralPath $zip -DestinationPath $RunnerDirectory
}
finally {
    if (Test-Path -LiteralPath $zip) { Remove-Item -LiteralPath $zip -Force }
}

Push-Location -LiteralPath $RunnerDirectory
try {
    $env:ACTIONS_RUNNER_INPUT_TOKEN = (Invoke-RestMethod -Method Post -Uri "$api/actions/runners/registration-token" -Headers $headers).token
    if (-not $env:ACTIONS_RUNNER_INPUT_TOKEN) { throw 'Registration token unavailable.' }
    & .\config.cmd --unattended --url "https://github.com/$repository" --name $name --labels arinspect-unity --ephemeral
    if ($LASTEXITCODE -ne 0) { throw 'GitHub Actions runner registration failed.' }
    [IO.File]::AppendAllText((Join-Path $RunnerDirectory '.env'), "`nACTIONS_RUNNER_HOOK_JOB_STARTED=$PSCommandPath`n")
}
finally {
    Remove-Item Env:ACTIONS_RUNNER_INPUT_TOKEN -ErrorAction SilentlyContinue
    Pop-Location
}
Write-Output "Registered offline for one ARInspect job. To start it, run: & '$RunnerDirectory\run.cmd'"
