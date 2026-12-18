#requires -Version 7.0
<#
.SYNOPSIS
    Test two independent Production hosts against the same changing, loopback-only model catalog.
.EXAMPLE
    ./tests/Test-ModelHosts.ps1 -ToolDownloadPath ./publish/ToolDownload -WebUIPath ./publish/WebUI
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$ToolDownloadPath,
    [Parameter(Mandatory)][string]$WebUIPath
)

$ErrorActionPreference = 'Stop'
$dotnet = (Get-Command dotnet -CommandType Application | Select-Object -First 1).Source
$api = '/api/Attachment/Models'
$storage = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0)
$processes = [Collections.Generic.List[Diagnostics.Process]]::new()

function Start-ModelHost([string]$Directory, [string]$App) {
    $dll = Get-Item -LiteralPath (Join-Path $Directory "$App.dll")
    $work = New-Item -ItemType Directory -Path (Join-Path $scratch.FullName $App)
    $start = [Diagnostics.ProcessStartInfo]::new($dotnet)
    $start.ArgumentList.Add($dll.FullName)
    # Exercise the standalone EXE's default root from an unrelated working directory.
    if ($App -ne 'ToolDownload') {
        $start.ArgumentList.Add('--contentRoot')
        $start.ArgumentList.Add($dll.DirectoryName)
    }
    $start.WorkingDirectory = $work.FullName
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    $envs = $start.Environment
    $envs.Clear()
    foreach ($key in 'SystemRoot','WINDIR','ProgramFiles','TEMP','TMP','TMPDIR','DOTNET_ROOT') {
        $value = [Environment]::GetEnvironmentVariable($key)
        if ($value) { $envs[$key] = $value }
    }
    foreach ($key in 'USERPROFILE','HOME','LOCALAPPDATA','APPDATA','XDG_DATA_HOME') { $envs[$key] = $work.FullName }
    $envs['ASPNETCORE_ENVIRONMENT'] = $envs['DOTNET_ENVIRONMENT'] = 'Production'
    $envs['ASPNETCORE_URLS'] = 'http://127.0.0.1:0'
    $envs['Logging__LogLevel__Microsoft.Hosting.Lifetime'] = 'Information'
    $envs['Logging__EventLog__LogLevel__Default'] = 'None'
    $envs['HTTP_PROXY'] = $envs['HTTPS_PROXY'] = $endpoint
    $envs['NO_PROXY'] = '127.0.0.1'
    $envs['ConnectionStrings__ToolBlockDatabase'] = 'OfflineSqlForbidden=true'
    $envs['ToolStorage__Provider'] = 'AzureStorage'
    # Simulate an inaccessible tool table without contacting Azure or using local credentials.
    $envs['ToolStorage__CatalogSource'] = 'Table'
    $envs['AZURE_TOKEN_CREDENTIALS'] = 'EnvironmentCredential'
    $envs['ToolStorage__BlobEndpoint'] = $endpoint
    $envs['ModelStorage__BlobEndpoint'] = "$endpoint/devstoreaccount1"

    # Let Kestrel allocate a fresh port atomically, never probing an existing site.
    $process = [Diagnostics.Process]::Start($start)
    $processes.Add($process)
    $stderr = $process.StandardError.ReadToEndAsync()
    $timer = [Diagnostics.Stopwatch]::StartNew()
    while ($timer.Elapsed.TotalSeconds -lt 25) {
        $read = $process.StandardOutput.ReadLineAsync()
        if (!$read.Wait(25000)) { break }
        if ($null -eq $read.Result) { throw "$App exited during startup. $($stderr.GetAwaiter().GetResult())" }
        if ($read.Result -match 'Now listening on: (http://127\.0\.0\.1:\d+)') {
            $null = $process.StandardOutput.ReadToEndAsync()
            return @{ App = $App; Origin = $Matches[1] }
        }
    }
    throw "$App did not start on loopback."
}

function Send-ModelCatalog {
    $connection = $storage.AcceptTcpClient()
    try {
        $connection.ReceiveTimeout = 3000
        $stream = $connection.GetStream()
        $reader = [IO.StreamReader]::new($stream)
        if ($reader.ReadLine() -cnotmatch '^GET /devstoreaccount1/models/catalog/v1\.json HTTP/') {
            throw 'Expected only the local model catalog request.'
        }
        while (($header = $reader.ReadLine())) {
            if ($header -match '^(Authorization|Cookie):') { throw 'Unexpected credentials on a public catalog request.' }
        }
        $status = if ($null -eq $manifest) { '404 Not Found' } else { '200 OK' }
        $body = [Text.Encoding]::UTF8.GetBytes([string]$manifest)
        $headers = "HTTP/1.1 $status`r`nContent-Type: application/json; charset=utf-8`r`n" +
            "Connection: close`r`nContent-Length: $($body.Length)`r`n`r`n"
        $bytes = [Text.Encoding]::ASCII.GetBytes($headers)
        $stream.Write($bytes, 0, $bytes.Length)
        $stream.Write($body, 0, $body.Length)
    } finally { $connection.Dispose() }
}

function Get-ModelPage($Site, [string]$Path, [int]$Expected = 200, [string]$ETag) {
    if ($Path -ne '/' -and $Path -notmatch '^/[^/\\]') { throw "$($Site.App) returned a non-local download link." }
    $request = [Net.Http.HttpRequestMessage]::new([Net.Http.HttpMethod]::Get, $Site.Origin + $Path)
    $response = $null
    try {
        if ($ETag) { $request.Headers.IfNoneMatch.ParseAdd($ETag) }
        $pending = $client.SendAsync($request)
        while (!$pending.IsCompleted) {
            if ($storage.Pending()) { Send-ModelCatalog }
            else { Start-Sleep -Milliseconds 10 }
        }
        $response = $pending.GetAwaiter().GetResult()
        if ([int]$response.StatusCode -ne $Expected) {
            throw "$($Site.App) $Path returned HTTP $([int]$response.StatusCode), expected $Expected."
        }
        return @{
            Body = $response.Content.ReadAsStringAsync().GetAwaiter().GetResult()
            ETag = [string]$response.Headers.ETag
            NoStore = $response.Headers.CacheControl.NoStore
            Location = $response.Headers.Location
        }
    } finally {
        if ($response) { $response.Dispose() }
        $request.Dispose()
    }
}

function Assert-ModelChange($Site) {
    $page = Get-ModelPage $Site '/models' 200 $Site.ETag
    if (!$page.NoStore -or !$page.ETag -or $page.ETag -ceq $Site.ETag -or
        $page.Body -cnotmatch 'data-catalog-revision="([^"]+)"' -or $page.ETag -cne ('W/"' + $Matches[1] + '"')) {
        throw "$($Site.App) expected a changed model revision matching the page ETag."
    }
    $Site.ETag = $page.ETag
    $null = Get-ModelPage $Site '/models' 304 $Site.ETag
    return [Net.WebUtility]::HtmlDecode($page.Body)
}

function Assert-NoModels($Site) {
    $items = ConvertFrom-Json -InputObject (Get-ModelPage $Site $api).Body -NoEnumerate
    if ($items -isnot [array] -or $items.Count -ne 0) { throw "$($Site.App) expected an empty model API array." }
}

$tempRoot = Get-Item -LiteralPath ([IO.Path]::GetTempPath())
$testName = 'model-hosts-' + [guid]::NewGuid().ToString('N')
$scratch = New-Item -ItemType Directory -Path (Join-Path $tempRoot.FullName $testName)
$handler = [Net.Http.HttpClientHandler]::new()
$handler.UseProxy = $false
$handler.AllowAutoRedirect = $false
$client = [Net.Http.HttpClient]::new($handler)
$client.Timeout = [TimeSpan]::FromSeconds(15)
try {
    $storage.Start()
    $endpoint = "http://127.0.0.1:$($storage.LocalEndpoint.Port)"
    $sites = @(
        Start-ModelHost $ToolDownloadPath 'ToolDownload'
        Start-ModelHost $WebUIPath 'Clear.CloudPlatform.WebUI'
    )
    $manifest = $null
    foreach ($site in $sites) {
        $homePage = Get-ModelPage $site '/' 503
        if (!$homePage.NoStore -or $homePage.ETag -or !$homePage.Body.Contains('href="/models"')) {
            throw "$($site.App) did not preserve the model tab when the tool table was unavailable."
        }
        if (!(Get-ModelPage $site '/css/downloads.css').Body.Contains('.catalog-tabs') -or
            !(Get-ModelPage $site '/js/downloads.js').Body.Contains('checkForUpdates')) {
            throw "$($site.App) did not serve the linked download assets."
        }
        $html = [Net.WebUtility]::HtmlDecode((Get-ModelPage $site '/models').Body)
        if (!$html.Contains('模型列表暂时无法访问') -or $html.Contains('class="model model-grid"')) {
            throw "$($site.App) did not distinguish a missing catalog from a valid empty list."
        }
    }
    Write-Output 'PASS both hosts: linked static files and model navigation during a tool outage.'
    $manifest = '{"schema":1,"items":[]}'
    foreach ($site in $sites) {
        if (!(Assert-ModelChange $site).Contains('暂无可下载的模型')) { throw "$($site.App) missing empty model state." }
        Assert-NoModels $site
    }
    Write-Output 'PASS both hosts: catalog missing, recovery, empty list, conditional HTTP 304.'

    $model = @{ name = '中文夹具 A&B'; blobName = '子目录/夹具 01.glb'; etag = 'abc' }
    $encoded = ($model.blobName.Split('/') | ForEach-Object { [uri]::EscapeDataString($_) }) -join '/'
    foreach ($version in 'abc','def') {
        # Replacing a file in place changes only the Blob ETag. Both pages must refresh.
        $model.etag = $version
        $manifest = @{ schema = 1; items = @($model) } | ConvertTo-Json -Depth 4 -Compress
        foreach ($site in $sites) {
            $html = Assert-ModelChange $site
            $items = ConvertFrom-Json -InputObject (Get-ModelPage $site $api).Body -NoEnumerate
            if ($items -isnot [array] -or $items.Count -ne 1 -or $items[0].name -cne $model.name -or
                !$items[0].url -or !$html.Contains($model.name) -or !$html.Contains('href="' + $items[0].url + '"')) {
                throw "$($site.App) model page and API do not match the current upload."
            }
            $site.Link = $items[0].url
            $target = (Get-ModelPage $site $site.Link 302).Location
            if (!$target -or $target.GetLeftPart([UriPartial]::Path) -cne "$endpoint/devstoreaccount1/models/$encoded") {
                throw "$($site.App) redirected to the wrong model or encoded the path incorrectly."
            }
        }
    }
    Write-Output 'PASS both hosts: Chinese names and paths, upload, replacement, changed ETags, HTTP 302.'

    $manifest = '{"schema":1,"items":[]}'
    foreach ($site in $sites) {
        if ((Assert-ModelChange $site).Contains($model.name)) { throw "$($site.App) still shows a removed model." }
        Assert-NoModels $site
        $null = Get-ModelPage $site $site.Link 404
    }
    foreach ($badPath in '../escape.glb','/absolute.glb','outside\escape.glb','https://invalid.example/escape.glb') {
        $model.blobName = $badPath
        $manifest = @{ schema = 1; items = @($model) } | ConvertTo-Json -Depth 4 -Compress
        foreach ($site in $sites) {
            Assert-NoModels $site
            if ([Net.WebUtility]::HtmlDecode((Get-ModelPage $site '/models').Body).Contains($model.name)) {
                throw "$($site.App) accepted an unsafe model path."
            }
        }
    }
    Write-Output 'PASS both hosts: deletion, retired links return 404, unsafe paths rejected.'
} finally {
    $client.Dispose()
    $storage.Stop()
    foreach ($process in $processes) {
        if (!$process.HasExited) { $process.Kill(); $process.WaitForExit() }
        $process.Dispose()
    }
    $dir = Get-Item -LiteralPath $scratch.FullName -Force
    if ($dir.Parent.FullName -eq [IO.Path]::TrimEndingDirectorySeparator($tempRoot.FullName) -and
        $dir.Name -ceq $testName -and !($dir.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        Remove-Item -LiteralPath $dir.FullName -Recurse -Force
    }
}
