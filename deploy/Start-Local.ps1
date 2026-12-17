[CmdletBinding(DefaultParameterSetName = 'Profile')]
param(
    [Parameter(ParameterSetName = 'Profile')][string]$ProfilePath,
    [Parameter(Mandatory, ParameterSetName = 'Emulator')][switch]$UseAzurite,
    [Parameter(Mandatory, ParameterSetName = 'Azure')][guid]$TenantId,
    [Parameter(Mandatory, ParameterSetName = 'Azure')][guid]$ClientId,
    [Parameter(Mandatory, ParameterSetName = 'Azure')][string]$ClientCertificatePath,
    [ValidateRange(1, 65535)][int]$Port = 9005,
    [switch]$CheckOnly
)

$ErrorActionPreference = 'Stop'
if ($PSCmdlet.ParameterSetName -eq 'Profile') {
    if (!$ProfilePath) { $ProfilePath = Join-Path $PSScriptRoot '..\artifacts\identities.json' }
    $profileData = Get-Content -Raw -LiteralPath $ProfilePath | ConvertFrom-Json
    $TenantId = [guid]$profileData.TenantId
    $ClientId = [guid]$profileData.ClientId
    $ClientCertificatePath = $profileData.ClientCertificatePath
}
$site = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\artifacts\site'))
$url = "http://127.0.0.1:$Port"
foreach ($file in 'ToolDownload.exe','ToolDownload.dll','ToolDownload.runtimeconfig.json','ToolDownload.deps.json',
                  'wwwroot/css/downloads.css','wwwroot/js/downloads.js') {
    if (!(Test-Path -LiteralPath (Join-Path $site $file) -PathType Leaf)) {
        throw "Missing published file $file. Run Publish-Web.ps1 first."
    }
}
if (Get-ChildItem -LiteralPath $site -Recurse -Force | Where-Object {
    $_.Attributes -band [IO.FileAttributes]::ReparsePoint -or $_.Name -match '^appsettings.*\.json$|\.(pfx|p12|pem|key|env)$'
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
$settings['ToolStorage__AccountName'] = 'toolsdownloadsa'
$settings['ToolStorage__ContainerName'] = 'tools'
$settings['ToolStorage__TableName'] = 'ToolReleases'
if ($UseAzurite) {
    $settings['ToolStorage__TableConnectionString'] = 'UseDevelopmentStorage=true'
    $settings['ToolStorage__BlobEndpoint'] = 'http://127.0.0.1:10000/devstoreaccount1'
} else {
    if (!$TenantId -or !$ClientId -or $TenantId -eq [guid]::Empty -or $ClientId -eq [guid]::Empty) {
        throw 'Provide the Entra tenant and reader application IDs.'
    }
    $reader = Get-Item -LiteralPath $ClientCertificatePath
    if ($reader -isnot [IO.FileInfo] -or !$reader.Length -or $reader.Extension -notin '.pfx','.p12','.pem' -or
        $reader.FullName.StartsWith("$site\", 'OrdinalIgnoreCase')) {
        throw 'Provide a protected reader certificate (PFX or PEM) outside the website.'
    }
    $settings['AZURE_TENANT_ID'] = $TenantId.ToString()
    $settings['AZURE_CLIENT_ID'] = $ClientId.ToString()
    $settings['AZURE_CLIENT_CERTIFICATE_PATH'] = $reader.FullName
}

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
} finally { $process.Dispose() }
