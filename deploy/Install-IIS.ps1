[CmdletBinding(DefaultParameterSetName = 'Azure')]
param(
    [Parameter(Mandatory, ParameterSetName = 'Emulator')][switch]$UseAzurite,
    [Parameter(Mandatory, ParameterSetName = 'Azure')][guid]$TenantId,
    [Parameter(Mandatory, ParameterSetName = 'Azure')][guid]$ClientId,
    [Parameter(Mandatory, ParameterSetName = 'Azure')][string]$ClientCertificatePath,
    [string]$Source,
    [string]$SiteRoot = (Join-Path $env:SystemDrive 'inetpub\tool_download'),
    [ValidatePattern('^[a-zA-Z0-9_-]+$')][string]$SiteName = 'tools-download',
    [ValidateRange(1, 65535)][int]$Port = 9005,
    [string]$HostName,
    [string]$HttpsCertificateThumbprint,
    [string]$HostingBundlePath,
    [switch]$LogInstall,
    [switch]$CheckOnly
)

$ErrorActionPreference = 'Stop'
if ($LogInstall) {
    $logFile = Join-Path $env:TEMP ('tools-download-iis-' + (Get-Date -Format 'yyyyMMdd-HHmmss') + '.log')
    Start-Transcript -Path $logFile -NoClobber | Out-Null
}
if (!$Source) { $Source = Join-Path $PSScriptRoot '..\artifacts\site' }
$sourcePath = (Resolve-Path -LiteralPath $Source).Path
$root = [IO.Path]::GetFullPath($SiteRoot).TrimEnd('\')
$ownerFile = Join-Path $root '.tool-download-site'
$releaseParent = Join-Path $root 'releases'
$isHttps = [bool]$HostName
if ($isHttps -ne [bool]$HttpsCertificateThumbprint) { throw 'Specify both HostName and HttpsCertificateThumbprint for HTTPS.' }
if ($UseAzurite -and $isHttps) { throw 'Azurite is restricted to a local loopback binding.' }
if ($isHttps) {
    if ([Uri]::CheckHostName($HostName) -ne 'Dns' -or $HttpsCertificateThumbprint -notmatch '^[a-fA-F0-9]{40}$') {
        throw 'Expected a DNS host name and a certificate thumbprint.'
    }
    if (!$PSBoundParameters.ContainsKey('Port')) { $Port = 443 }
    $certificate = Get-Item -LiteralPath "Cert:\LocalMachine\My\$HttpsCertificateThumbprint"
    if (!$certificate.HasPrivateKey -or $certificate.NotAfter -lt (Get-Date) -or $certificate.NotBefore -gt (Get-Date)) {
        throw 'HTTPS certificate must be valid and have a private key.'
    }
    $binding = '*:{0}:{1}' -f $Port, $HostName
    $siteUrl = 'https://{0}:{1}' -f $HostName, $Port
} else {
    $binding = '127.0.0.1:{0}:' -f $Port
    $siteUrl = "http://127.0.0.1:$Port"
}

foreach ($file in 'ToolDownload.dll','ToolDownload.runtimeconfig.json','web.config','wwwroot/css/downloads.css','wwwroot/js/downloads.js') {
    if (!(Test-Path -LiteralPath (Join-Path $sourcePath $file) -PathType Leaf)) { throw "Missing published file $file. Run Publish-Web.ps1 first." }
}
$unexpected = Get-ChildItem -LiteralPath $sourcePath -Recurse -Force | Where-Object {
    $_.Attributes -band [IO.FileAttributes]::ReparsePoint -or $_.Name -match '^appsettings.*\.json$|\.(pfx|p12|pem|key|env)$'
}
if ($unexpected) { throw 'Use a clean publish directory without settings, certificates, or symbolic links.' }
$config = [xml](Get-Content -LiteralPath (Join-Path $sourcePath 'web.config') -Raw)
$aspNetCore = $config.SelectSingleNode('/configuration/location/system.webServer/aspNetCore')
if (!$aspNetCore -or $aspNetCore.HasAttribute('environmentVariables') -or $aspNetCore.SelectSingleNode('environmentVariables')) {
    throw 'Expected the unmodified IIS web.config produced by Publish-Web.ps1.'
}
if ($root -notmatch '^[a-zA-Z]:\\.' -or $root.StartsWith("$sourcePath\", 'OrdinalIgnoreCase') -or
    $sourcePath.StartsWith("$root\", 'OrdinalIgnoreCase') -or $root -eq $sourcePath) {
    throw 'The IIS root must be a separate local directory.'
}
$owned = Test-Path -LiteralPath $ownerFile -PathType Leaf
if ((Test-Path -LiteralPath $root) -and (!$owned -or (Get-Content -LiteralPath $ownerFile -Raw).Trim() -ne $SiteName)) {
    throw 'The target directory already exists and does not belong to this site.'
}

$settings = @{
    'ASPNETCORE_ENVIRONMENT' = 'Production'
    'ToolStorage__AccountName' = 'toolsdownloadsa'
    'ToolStorage__ContainerName' = 'tools'
    'ToolStorage__TableName' = 'ToolReleases'
}
if ($UseAzurite) {
    $settings['ToolStorage__TableConnectionString'] = 'UseDevelopmentStorage=true'
    $settings['ToolStorage__BlobEndpoint'] = 'http://127.0.0.1:10000/devstoreaccount1'
} else {
    $reader = Get-Item -LiteralPath $ClientCertificatePath
    if ($reader.PSIsContainer -or $reader.Extension -notin '.pfx','.p12','.pem' -or
        $reader.FullName.StartsWith("$root\", 'OrdinalIgnoreCase') -or
        $reader.FullName.StartsWith("$sourcePath\", 'OrdinalIgnoreCase')) {
        throw 'The Entra client certificate must be a protected PFX or PEM outside the website and source.'
    }
    $settings['AZURE_TENANT_ID'] = $TenantId.ToString()
    $settings['AZURE_CLIENT_ID'] = $ClientId.ToString()
    $settings['AZURE_CLIENT_CERTIFICATE_PATH'] = $reader.FullName
}

# Pinned to the Microsoft .NET 10 release manifest. Check both the file hash and the signing chain.
$bundleUrl = 'https://builds.dotnet.microsoft.com/dotnet/aspnetcore/Runtime/10.0.16/dotnet-hosting-10.0.16-win.exe'
$bundleHash = '8b485eb2eee014129b8f622774329b7cccde1ebfce862a7f8a5fd48b3ba37c787e8a19c656915d914dd0522e828ad55d1c175a7756a545a6c4af832107baecee'
function Assert-HostingBundle([string]$Path) {
    if ((Get-FileHash -LiteralPath $Path -Algorithm SHA512).Hash -ne $bundleHash) { throw 'Hosting Bundle SHA-512 mismatch.' }
    $signature = Get-AuthenticodeSignature -LiteralPath $Path
    if ($signature.Status -ne 'Valid' -or $signature.SignerCertificate.Subject -notmatch '(^|, )O=Microsoft Corporation(,|$)') {
        throw 'Expected a valid Microsoft Corporation Authenticode signature.'
    }
}
if ($HostingBundlePath) {
    $HostingBundlePath = (Resolve-Path -LiteralPath $HostingBundlePath).Path
    Assert-HostingBundle $HostingBundlePath
}
if ($CheckOnly) {
    Write-Output "Publish and parameter checks passed. Binding $siteUrl. Site and app pool $SiteName."
    return
}
if (![Environment]::Is64BitProcess -or $PSVersionTable.PSEdition -ne 'Desktop' -or
    !([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole('Administrator')) {
    throw 'Run this script in elevated 64-bit Windows PowerShell 5.1.'
}

$iisDll = Join-Path $env:windir 'System32\inetsrv\Microsoft.Web.Administration.dll'
$newIis = !(Get-Service -Name W3SVC -ErrorAction SilentlyContinue)
$newConfig = !(Test-Path -LiteralPath (Join-Path $env:windir 'System32\inetsrv\config\applicationHost.config'))
if ($newIis -or !(Test-Path -LiteralPath $iisDll)) {
    $features = Enable-WindowsOptionalFeature -Online -FeatureName IIS-WebServerRole,IIS-WebServer,IIS-StaticContent,IIS-ManagementConsole -All -NoRestart
    if ($features.RestartNeeded -contains $true) { throw 'IIS needs a Windows restart. Rerun this script after the restart.' }
}
Add-Type -Path $iisDll
$manager = New-Object Microsoft.Web.Administration.ServerManager
try {
    # A newly enabled IIS creates an unrestricted placeholder site on port 80.
    $placeholder = $manager.Sites['Default Web Site']
    if ($newIis -and $newConfig -and $placeholder -and $placeholder.Bindings.Count -eq 1 -and
        $placeholder.Bindings[0].BindingInformation -eq '*:80:' -and
        $placeholder.Applications['/'].VirtualDirectories['/'].PhysicalPath -eq '%SystemDrive%\inetpub\wwwroot') {
        $placeholder.ServerAutoStart = $false
        $manager.CommitChanges()
        if ($placeholder.State -eq 'Started') { $placeholder.Stop() | Out-Null }
    }
    $hasModule = $manager.GetApplicationHostConfiguration().GetSection('system.webServer/globalModules').GetCollection() |
        Where-Object { $_.GetAttributeValue('name') -eq 'AspNetCoreModuleV2' }
} finally { $manager.Dispose() }

$hasRuntime = Test-Path -Path "$env:ProgramFiles\dotnet\shared\Microsoft.AspNetCore.App\10.0.*"
if (!$hasModule -or !$hasRuntime) {
    if (!$HostingBundlePath) {
        $installerDir = New-Item -ItemType Directory -Path (Join-Path $env:TEMP ("ToolDownloadSetup-" + [guid]::NewGuid().ToString('N')))
        $HostingBundlePath = Join-Path $installerDir.FullName 'dotnet-hosting-10.0.16-win.exe'
        Invoke-WebRequest -Uri $bundleUrl -OutFile $HostingBundlePath -UseBasicParsing
    }
    Assert-HostingBundle $HostingBundlePath
    $installer = Start-Process -FilePath $HostingBundlePath -ArgumentList '/install','/quiet','/norestart' -Wait -PassThru -WindowStyle Hidden
    if ($installer.ExitCode -eq 3010) { throw 'Hosting Bundle requires a restart. Rerun after restarting Windows.' }
    if ($installer.ExitCode -ne 0) { throw "Hosting Bundle failed with exit code $($installer.ExitCode)." }
}

Start-Service -Name W3SVC
$manager = New-Object Microsoft.Web.Administration.ServerManager
try {
    $module = $manager.GetApplicationHostConfiguration().GetSection('system.webServer/globalModules').GetCollection() |
        Where-Object { $_.GetAttributeValue('name') -eq 'AspNetCoreModuleV2' }
    if (!$module) { throw 'AspNetCoreModuleV2 was not registered. Repair the Microsoft Hosting Bundle after enabling IIS.' }
    $site = $manager.Sites[$SiteName]
    $pool = $manager.ApplicationPools[$SiteName]
    if (!$owned -and ($site -or $pool)) { throw 'Another site or pool already uses this name.' }
    if ($site -and ($site.Applications.Count -ne 1 -or $site.Bindings.Count -ne 1 -or
        $site.Applications['/'].ApplicationPoolName -ne $SiteName -or
        !$site.Applications['/'].VirtualDirectories['/'].PhysicalPath.StartsWith("$releaseParent\", 'OrdinalIgnoreCase'))) {
        throw 'The existing IIS site is not managed by this deployment.'
    }
    foreach ($other in $manager.Sites) {
        if ($other.Name -eq $SiteName) { continue }
        if ($other.Bindings | Where-Object { $_.BindingInformation -eq $binding }) { throw 'Another site already owns this binding.' }
        if ($other.Applications | Where-Object { $_.ApplicationPoolName -eq $SiteName }) { throw 'A different site uses this pool.' }
    }
    if (!$owned) {
        New-Item -ItemType Directory -Path $root -ErrorAction Stop | Out-Null
        Set-Content -LiteralPath $ownerFile -Value $SiteName -Encoding Ascii
    }
    if (!$pool) { $pool = $manager.ApplicationPools.Add($SiteName) }
    $pool.ManagedRuntimeVersion = ''
    $pool.ProcessModel.IdentityType = 'ApplicationPoolIdentity'
    $pool.ProcessModel.LoadUserProfile = $true
    $manager.CommitChanges()
} finally { $manager.Dispose() }

# Prepare a new directory before switching only this site's physical path.
$target = Join-Path $releaseParent ([guid]::NewGuid().ToString('N'))
New-Item -Path $target -ItemType Directory -Force | Out-Null
Get-ChildItem -LiteralPath $sourcePath -Force | Copy-Item -Destination $target -Recurse
$variables = $aspNetCore.AppendChild($config.CreateElement('environmentVariables'))
foreach ($entry in $settings.GetEnumerator()) {
    $variable = $variables.AppendChild($config.CreateElement('environmentVariable'))
    $variable.SetAttribute('name', $entry.Key)
    $variable.SetAttribute('value', $entry.Value)
}
$config.Save((Join-Path $target 'web.config'))
$poolAccount = "IIS AppPool\$SiteName"
& icacls.exe $target /grant:r "$($poolAccount):(OI)(CI)RX" | Out-Null
if ($LASTEXITCODE) { throw 'Could not grant read access to the site.' }
if (!$UseAzurite) {
    & icacls.exe $reader.FullName /grant:r "$($poolAccount):R" | Out-Null
    if ($LASTEXITCODE) { throw 'Could not grant access to the reader certificate.' }
}

$manager = New-Object Microsoft.Web.Administration.ServerManager
try {
    $site = $manager.Sites[$SiteName]
    if (!$site) {
        if ($isHttps) {
            $site = $manager.Sites.Add($SiteName, $binding, $target, $certificate.GetCertHash(), 'My',
                [Microsoft.Web.Administration.SslFlags]::Sni)
        } else {
            $site = $manager.Sites.Add($SiteName, 'http', $binding, $target)
        }
    } else {
        $site.Applications['/'].VirtualDirectories['/'].PhysicalPath = $target
        $site.Bindings.Clear()
        if ($isHttps) {
            $site.Bindings.Add($binding, $certificate.GetCertHash(), 'My', [Microsoft.Web.Administration.SslFlags]::Sni) | Out-Null
        } else {
            $site.Bindings.Add($binding, 'http') | Out-Null
        }
    }
    $site.Applications['/'].ApplicationPoolName = $SiteName
    $site.ServerAutoStart = $true
    $manager.CommitChanges()
} finally { $manager.Dispose() }

$manager = New-Object Microsoft.Web.Administration.ServerManager
try {
    $pool = $manager.ApplicationPools[$SiteName]
    if ($pool.State -eq 'Stopped') { $pool.Start() | Out-Null }
    elseif ($pool.State -eq 'Started') { $pool.Recycle() | Out-Null }
    $site = $manager.Sites[$SiteName]
    if ($site.State -eq 'Stopped') { $site.Start() | Out-Null }
} finally { $manager.Dispose() }
Write-Output "IIS site configured at $siteUrl. Health endpoint $siteUrl/health."
if ($LogInstall) { Stop-Transcript | Out-Null }
