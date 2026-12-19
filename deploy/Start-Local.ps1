[CmdletBinding()]
param(
    [string]$Source,
    [ValidateRange(1, 65535)][int]$Port = 9005,
    [switch]$CheckOnly
)

$ErrorActionPreference = 'Stop'
if (!$Source) { $Source = Join-Path $PSScriptRoot '..\artifacts\site-function' }
if (!(Test-Path -LiteralPath $Source -PathType Container)) {
    throw 'Run Publish-Web.ps1 first or specify the current release with -Source.'
}
$site = (Resolve-Path -LiteralPath $Source).Path
$url = "http://127.0.0.1:$Port"
foreach ($file in 'ToolDownload.exe','ToolDownload.dll','ToolDownload.runtimeconfig.json','ToolDownload.deps.json',
                  'wwwroot/css/downloads.css','wwwroot/js/downloads.js') {
    if (!(Test-Path -LiteralPath (Join-Path $site $file) -PathType Leaf)) {
        throw "Missing published file $file. Run Publish-Web.ps1 first."
    }
}
if (Get-ChildItem -LiteralPath $site -Recurse -Force | Where-Object {
    $_.Attributes -band [IO.FileAttributes]::ReparsePoint -or $_.Name -match '^(appsettings.*|reader|identities|catalog\.v1)\.json$|^key-.*\.xml$|^Azure\.(Identity|Data\.Tables)\.dll$|\.(pfx|p12|pem|key|env)$'
}) { throw 'Use a clean publish directory without settings, certificates, or symbolic links.' }

# Build an isolated child environment. In particular, do not inherit a storage connection,
# alternate Kestrel listeners, or any Azure, GitHub, or Android credentials from the shell.
$start = [Diagnostics.ProcessStartInfo]::new((Join-Path $site 'ToolDownload.exe'))
$start.UseShellExecute = $false
$start.CreateNoWindow = $true
$start.WindowStyle = 'Hidden'
$start.WorkingDirectory = $site
$settings = $start.EnvironmentVariables
$settings.Clear()
foreach ($name in 'SystemRoot','SystemDrive','WINDIR','ProgramFiles','ProgramData','TEMP','TMP','USERPROFILE',
                  'APPDATA','LOCALAPPDATA','DOTNET_ROOT','DOTNET_ROOT_X64') {
    $value = [Environment]::GetEnvironmentVariable($name)
    if ($value) { $settings[$name] = $value }
}
$settings['ASPNETCORE_ENVIRONMENT'] = 'Production'
$settings['ASPNETCORE_URLS'] = $url
$listeners = [Net.NetworkInformation.IPGlobalProperties]::GetIPGlobalProperties().GetActiveTcpListeners()
if ($listeners | Where-Object { $_.Port -eq $Port -and $_.Address.ToString() -in '127.0.0.1','0.0.0.0','::' }) {
    throw "Port $Port is in use. Select another local port with -Port."
}
if ($CheckOnly) {
    Write-Output "Local publish, parameter and port checks passed for $url. Storage was not contacted."
    return
}

$process = [Diagnostics.Process]::Start($start)
try {
    if ($process.WaitForExit(1000)) { throw "ToolDownload exited at startup with code $($process.ExitCode)." }
    [pscustomobject]@{ ProcessId = $process.Id; Url = $url; Health = "$url/health" }
    Write-Host "Check $url/health and both download tabs to verify access to the download API."
} finally { $process.Dispose() }
