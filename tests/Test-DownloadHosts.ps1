#requires -Version 7.0
<#
.SYNOPSIS
    Test both Production hosts without Azure credentials against an offline download Function.
.EXAMPLE
    ./tests/Test-DownloadHosts.ps1 -WebUIPath ./publish/WebUI -ToolDownloadPath ./publish/ToolDownload
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$WebUIPath,
    [Parameter(Mandatory)][string]$ToolDownloadPath,
    [ValidateSet('All','Tools','Models')][string]$Suite = 'All'
)

$ErrorActionPreference = 'Stop'
$dotnet = (Get-Command dotnet -CommandType Application | Select-Object -First 1).Source
$listener = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0)
$processes = [Collections.Generic.List[Diagnostics.Process]]::new()
$lists = @{ tools = @(); models = @() }
$fault = @{}
$blobOrigin = 'https://toolsdownloadsa.blob.core.windows.net'
$toolApi = '/api/Attachment/ToolsBlocks'
$modelApi = '/api/Attachment/Models'

function Start-DownloadHost([string]$Directory, [string]$App, [switch]$EmptyProvider) {
    $dll = Get-Item -LiteralPath (Join-Path $Directory "$App.dll")
    $work = New-Item -ItemType Directory -Path (Join-Path $scratch.FullName "$App-$($processes.Count)")
    $start = [Diagnostics.ProcessStartInfo]::new($dotnet)
    $start.ArgumentList.Add($dll.FullName)
    # Launch from an unrelated working directory to exercise the standalone host's default root.
    if ($App -ne 'ToolDownload') {
        $start.ArgumentList.Add('--contentRoot')
        $start.ArgumentList.Add($dll.DirectoryName)
    }
    if ($EmptyProvider) { $start.ArgumentList.Add('--ToolStorage:Provider=') }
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
    foreach ($key in 'USERPROFILE','HOME','LOCALAPPDATA','APPDATA','ProgramData','XDG_DATA_HOME') { $envs[$key] = $work.FullName }
    $envs['ASPNETCORE_ENVIRONMENT'] = $envs['DOTNET_ENVIRONMENT'] = 'Production'
    $envs['ASPNETCORE_URLS'] = 'http://127.0.0.1:0'
    $envs['Logging__LogLevel__Microsoft.Hosting.Lifetime'] = 'Information'
    $envs['Logging__EventLog__LogLevel__Default'] = 'None'
    # Catch accidental outbound requests and fail if the site attempts an Azure login or a Blob read.
    $envs['HTTP_PROXY'] = $envs['HTTPS_PROXY'] = $endpoint
    $envs['NO_PROXY'] = '127.0.0.1'
    $envs['ConnectionStrings__ToolBlockDatabase'] = 'OfflineSqlForbidden=true'
    $envs['DownloadApi__BaseUrl'] = "$endpoint/api/v1/"
    if ($EmptyProvider) {
        # A server upgraded in place might still have settings from the old direct Table reader.
        $envs['ToolStorage__TableConnectionString'] = 'ObsoleteConfiguration=true'
        $envs['ModelStorage__TableConnectionString'] = 'ObsoleteConfiguration=true'
    }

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
            return @{ App = $App; Origin = $Matches[1]; Tags = @{} }
        }
    }
    throw "$App did not start on loopback."
}

# Each request must be an anonymous GET to a fixed route. Never print a rejected URL
# or header in case it contains sensitive data forwarded by a misconfigured site.
function Send-FunctionResult {
    $connection = $listener.AcceptTcpClient()
    try {
        $connection.ReceiveTimeout = 3000
        $stream = $connection.GetStream()
        $reader = [IO.StreamReader]::new($stream)
        if ($reader.ReadLine() -cnotmatch '^GET /api/v1/(tools|models) HTTP/') {
            throw 'Unexpected method, path or query sent to the download Function.'
        }
        $route = $Matches[1]
        $uncached = $false
        while (($header = $reader.ReadLine())) {
            if ($header -match '^(Authorization|Proxy-Authorization|Cookie|X-Functions-Key|X-Api-Key):') {
                throw "Expected an anonymous request to $route."
            }
            if ($header -match '^Cache-Control:.*\bno-cache\b') { $uncached = $true }
        }
        if (!$uncached) { throw "Expected a fresh request to $route." }
        $status = '200 OK'
        $extra = ''
        $json = ConvertTo-Json -InputObject @{ items = $lists[$route] } -Depth 5 -Compress
        switch ($fault[$route]) {
            'unavailable' { $status = '503 Service Unavailable' }
            'redirect' {
                $status = '302 Found'
                $extra = "Location: $endpoint/unexpected`r`n"
            }
            'invalid' { $json = '{"status":"upstream-failed"}' }
        }
        $body = [Text.Encoding]::UTF8.GetBytes($json)
        $headers = "HTTP/1.1 $status`r`nContent-Type: application/json; charset=utf-8`r`n$extra"
        $headers += "Cache-Control: no-store`r`nConnection: close`r`nContent-Length: $($body.Length)`r`n`r`n"
        $bytes = [Text.Encoding]::ASCII.GetBytes($headers)
        $stream.Write($bytes, 0, $bytes.Length)
        $stream.Write($body, 0, $body.Length)
        return $route
    } finally { $connection.Dispose() }
}

function Get-TestPage($Site, [string]$Path, [int]$Expected = 200, [string]$ETag) {
    if ($Path -ne '/' -and $Path -notmatch '^/[^/\\]') { throw "$($Site.App) returned a non-local download link." }
    $request = [Net.Http.HttpRequestMessage]::new([Net.Http.HttpMethod]::Get, $Site.Origin + $Path)
    $response = $null
    try {
        # Browser authentication must never be forwarded to the anonymous Function.
        $request.Headers.Add('Authorization', 'Bearer offline-dummy')
        $request.Headers.Add('Cookie', 'test=offline-dummy')
        if ($ETag) { $request.Headers.IfNoneMatch.ParseAdd($ETag) }
        $pending = $client.SendAsync($request)
        $reads = @()
        while (!$pending.IsCompleted) {
            if ($listener.Pending()) { $reads += Send-FunctionResult }
            else { Start-Sleep -Milliseconds 10 }
        }
        $response = $pending.GetAwaiter().GetResult()
        if ([int]$response.StatusCode -ne $Expected) {
            throw "$($Site.App) $Path returned HTTP $([int]$response.StatusCode), expected $Expected."
        }
        if ($Path -eq '/health') {
            if ($reads -notcontains 'tools' -or $reads -notcontains 'models') {
                throw "$($Site.App) health check did not read both Function endpoints."
            }
        } elseif ($Path -match '^/(css|js)/') {
            if ($reads.Count) { throw "$($Site.App) static assets triggered an unexpected network request." }
        } else {
            $model = $Path -eq '/models' -or $Path.StartsWith($modelApi)
            $route = if ($model) { 'models' } else { 'tools' }
            if (!$reads.Count -or ($reads -cne $route)) { throw "$($Site.App) $Path expected fresh reads only from $route." }
            if ($Path -in '/','/models',$toolApi,$modelApi -and ($Expected -eq 200 -or $Path -in '/','/models')) {
                $header = if ($model) { 'X-Model-Catalog' } else { 'X-Tool-Catalog' }
                $source = if ($Expected -eq 503) { 'unavailable' } else { 'function' }
                if (($response.Headers.GetValues($header) -join ',') -cne $source) {
                    throw "$($Site.App) $Path expected $header to report $source."
                }
            }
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

function Assert-PageChange($Site, [string]$Path) {
    $page = Get-TestPage $Site $Path 200 $Site.Tags[$Path]
    if (!$page.NoStore -or !$page.ETag -or $page.ETag -ceq $Site.Tags[$Path] -or
        $page.Body -cnotmatch 'data-catalog-revision="([^"]+)"' -or $page.ETag -cne ('W/"' + $Matches[1] + '"')) {
        throw "$($Site.App) $Path expected a changed revision matching the page ETag."
    }
    $Site.Tags[$Path] = $page.ETag
    $null = Get-TestPage $Site $Path 304 $page.ETag
    return [Net.WebUtility]::HtmlDecode($page.Body)
}

function Assert-EmptyApi($Site, [string]$Path) {
    $items = ConvertFrom-Json -InputObject (Get-TestPage $Site $Path).Body -NoEnumerate
    if ($items -isnot [array] -or $items.Count -ne 0) { throw "$($Site.App) $Path expected an empty array." }
}

function Assert-FunctionOutage([string]$Route, [string]$Path, [string]$Api, [string]$Subject) {
    $fault[$Route] = 'unavailable'
    foreach ($site in $sites) {
        $page = Get-TestPage $site $Path 503 $site.Tags[$Path]
        $html = [Net.WebUtility]::HtmlDecode($page.Body)
        if (!$page.NoStore -or $page.ETag -or !$html.Contains('href="/models"') -or !$html.Contains('href="/"') -or
            !$html.Contains($Subject + '列表暂时无法访问') -or $html.Contains('class="catalog"')) {
            throw "$($site.App) $Path expected the unavailable state with navigation and no stale rows."
        }
        $null = Get-TestPage $site $Api 503
        $null = Get-TestPage $site $site.Link 503
        $null = Get-TestPage $site '/health' 503
        $other = if ($Path -eq '/') { '/models' } else { '/' }
        $null = Get-TestPage $site $other
    }
    foreach ($failure in 'redirect','invalid') {
        $fault[$Route] = $failure
        foreach ($site in $sites) {
            $null = Get-TestPage $site $Path 503 $site.Tags[$Path]
            $null = Get-TestPage $site $site.Link 503
        }
    }
    $fault.Remove($Route)
    foreach ($site in $sites) {
        $null = Get-TestPage $site $Path 304 $site.Tags[$Path]
        if ((Get-TestPage $site '/health').Body.Trim() -cne 'Healthy') { throw "$($site.App) did not recover." }
    }
    Write-Output "PASS both hosts: $Route response handling for 503, redirects, missing items and recovery."
}

function Test-Tools {
    $first = @{
        toolKey = 'smoke'; rowKey = 'build1'; id = [guid]::NewGuid().ToString()
        name = 'Offline probe'; platform = 'Android'; version = '1.0'; buildNumber = 1
        fileName = 'probe.apk'; sizeBytes = 1234; blobName = 'smoke/1.0/probe.apk'
        publishedAt = '2026-12-18T09:05:30Z'; sha256 = 'a' * 64; isSigned = $true
    }
    $firstLink = "$toolApi/smoke/build1/download"
    $lists.tools = @($first)
    foreach ($site in $sites) {
        $html = Assert-PageChange $site '/'
        $items = ConvertFrom-Json -InputObject (Get-TestPage $site $toolApi).Body -NoEnumerate
        if (!$html.Contains($first.name) -or !$html.Contains($first.fileName) -or !$html.Contains($firstLink) -or
            $items.Count -ne 1 -or $items[0].id -ne $first.id -or $items[0].url -cne $firstLink -or
            $items[0].name -cne $first.name -or $items[0].version -cne $first.version -or
            $items[0].fileName -cne $first.fileName -or $items[0].sizeBytes -ne $first.sizeBytes -or
            $items[0].sha256 -cne $first.sha256 -or $items[0].isSigned -ne $true) {
            throw "$($site.App) page and API do not match the release."
        }
        if ((Get-TestPage $site $firstLink 302).Location.AbsoluteUri -cne "$blobOrigin/tools/$($first.blobName)") {
            throw "$($site.App) returned the wrong Blob URL."
        }
    }
    $updated = $first.Clone()
    $updated.rowKey = 'build2'
    $updated.id = [guid]::NewGuid().ToString()
    $updated.version = '1.1'
    $updated.buildNumber = 2
    $updated.fileName = 'updated.apk'
    $updated.blobName = 'smoke/1.1/updated.apk'
    $updated.sizeBytes = 4294967297L
    $lists.tools = @($first, $updated)
    $legacy = "$toolApi/$($updated.id)/download"
    foreach ($site in $sites) {
        $html = Assert-PageChange $site '/'
        $items = ConvertFrom-Json -InputObject (Get-TestPage $site $toolApi).Body -NoEnumerate
        if ($html.IndexOf('updated.apk') -lt 0 -or $html.IndexOf('updated.apk') -ge $html.IndexOf('probe.apk') -or
            $items.Count -ne 2 -or $items[0].sizeBytes -ne 4294967297L -or $items[0].version -cne '1.1') {
            throw "$($site.App) expected the new version above the previous release and a 64-bit size."
        }
        $site.Link = "$toolApi/smoke/build2/download"
        foreach ($link in $site.Link, $legacy) {
            if ((Get-TestPage $site $link 302).Location.AbsoluteUri -cne "$blobOrigin/tools/$($updated.blobName)") {
                throw "$($site.App) $link returned the wrong updated URL."
            }
        }
    }
    Write-Output 'PASS both hosts: tool publication, history, Int32 and Int64 sizes, current and legacy redirects.'
    Assert-FunctionOutage 'tools' '/' $toolApi '工具'

    # Unpublishing removes an item from the Function response, including for previously issued links.
    $lists.tools = @($first)
    foreach ($site in $sites) {
        foreach ($link in $site.Link, $legacy) { $null = Get-TestPage $site $link 404 }
        $html = Assert-PageChange $site '/'
        if (!$html.Contains('probe.apk') -or $html.Contains('updated.apk')) {
            throw "$($site.App) did not remove the unpublished release."
        }
    }
    foreach ($badPath in 'smoke/../../outside/probe.apk','other/1.0/probe.apk','smoke/1.0/wrong.apk','smoke/1.0\outside/probe.apk') {
        $first.blobName = $badPath
        foreach ($site in $sites) {
            Assert-EmptyApi $site $toolApi
            $null = Get-TestPage $site $firstLink 404
        }
    }
    $lists.tools = @()
    foreach ($site in $sites) {
        if (!(Assert-PageChange $site '/').Contains('暂无可下载的工具')) { throw "$($site.App) missing empty tool state." }
        Assert-EmptyApi $site $toolApi
        $null = Get-TestPage $site $firstLink 404
    }
    Write-Output 'PASS both hosts: unpublished releases, unsafe paths and deleted tools return 404, empty list stays empty.'
}

function New-ModelRow([string]$BlobName) {
    $sha = [Security.Cryptography.SHA256]::Create()
    try { $bytes = $sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($BlobName)) }
    finally { $sha.Dispose() }
    return @{
        id = [BitConverter]::ToString($bytes).Replace('-','').ToLowerInvariant()
        name = '中文夹具 A&B'; blobName = $BlobName; revision = 'ba7816bf8f01cfea'
    }
}

function Test-Models {
    foreach ($site in $sites) {
        if (!(Assert-PageChange $site '/models').Contains('暂无可下载的模型')) {
            throw "$($site.App) missing empty model state."
        }
        Assert-EmptyApi $site $modelApi
    }
    $model = New-ModelRow '子目录/夹具 01.glb'
    $encoded = ($model.blobName.Split('/') | ForEach-Object { [uri]::EscapeDataString($_) }) -join '/'
    $lists.models = @($model)
    foreach ($version in 'ba7816bf8f01cfea','cb8379ac2098aa16') {
        # Replacing a file in place changes only the revision derived from the Blob ETag.
        $model.revision = $version
        foreach ($site in $sites) {
            $html = Assert-PageChange $site '/models'
            $items = ConvertFrom-Json -InputObject (Get-TestPage $site $modelApi).Body -NoEnumerate
            $expected = "$modelApi/$($model.id)/download?v=$version"
            if ($items -isnot [array] -or $items.Count -ne 1 -or $items[0].name -cne $model.name -or
                $items[0].url -cne $expected -or !$html.Contains($model.name) -or
                !$html.Contains('href="' + $expected + '"')) {
                throw "$($site.App) model page and API do not match the current upload."
            }
            # A link copied before replacement must also resolve to the latest revision.
            if ($site.ModelLink) {
                $previous = (Get-TestPage $site $site.ModelLink 302).Location
                if ($previous.Query -cne "?v=$version") { throw "$($site.App) served a stale model download." }
            }
            $site.ModelLink = $site.Link = $items[0].url
            $target = (Get-TestPage $site $site.Link 302).Location
            if (!$target -or $target.GetLeftPart([UriPartial]::Path) -cne "$blobOrigin/models/$encoded" -or
                $target.Query -cne "?v=$version") {
                throw "$($site.App) redirected to the wrong model or did not change the version query."
            }
        }
    }
    Write-Output 'PASS both hosts: Chinese names and paths, model upload, replacement, changed ETags and redirects.'
    Assert-FunctionOutage 'models' '/models' $modelApi '模型'

    $lists.models = @()
    foreach ($site in $sites) {
        if ((Assert-PageChange $site '/models').Contains($model.name)) { throw "$($site.App) kept a removed model." }
        Assert-EmptyApi $site $modelApi
        $null = Get-TestPage $site $site.Link 404
    }
    $invalid = foreach ($path in '../escape.glb','/absolute.glb','outside\escape.glb','https://invalid.example/escape.glb',
                              'catalog/data.glb','folder/%2e%2e/escape.glb','file.glb?sig=fake') {
        New-ModelRow $path
    }
    $wrongId = New-ModelRow 'different.glb'
    $wrongId.id = $model.id
    $wrongRevision = New-ModelRow 'invalid.glb'
    $wrongRevision.revision = '0123456789abcdef&sig=fake'
    foreach ($bad in $invalid + @($wrongId, $wrongRevision)) {
        $lists.models = @($bad)
        foreach ($site in $sites) {
            Assert-EmptyApi $site $modelApi
            $null = Get-TestPage $site "$modelApi/$($bad.id)/download" 404
        }
    }
    $lists.models = @()
    Write-Output 'PASS both hosts: model deletion, retired links, invalid revisions, mismatched IDs and unsafe paths return 404.'
}

$tempRoot = Get-Item -LiteralPath ([IO.Path]::GetTempPath())
$testName = 'download-hosts-' + [guid]::NewGuid().ToString('N')
$scratch = New-Item -ItemType Directory -Path (Join-Path $tempRoot.FullName $testName)
$handler = [Net.Http.HttpClientHandler]::new()
$handler.UseProxy = $false
$handler.AllowAutoRedirect = $false
$client = [Net.Http.HttpClient]::new($handler)
$client.Timeout = [TimeSpan]::FromSeconds(15)
try {
    $listener.Start()
    $endpoint = "http://127.0.0.1:$($listener.LocalEndpoint.Port)"
    $sites = @(
        Start-DownloadHost $ToolDownloadPath 'ToolDownload'
        Start-DownloadHost $WebUIPath 'Clear.CloudPlatform.WebUI'
    )
    foreach ($site in $sites) {
        if (!(Get-TestPage $site '/css/downloads.css').Body.Contains('.catalog-tabs') -or
            !(Get-TestPage $site '/js/downloads.js').Body.Contains('checkForUpdates')) {
            throw "$($site.App) did not serve the download assets."
        }
    }
    if ($Suite -ne 'Models') {
        Test-Tools
        $legacySite = Start-DownloadHost $WebUIPath 'Clear.CloudPlatform.WebUI' -EmptyProvider
        Assert-EmptyApi $legacySite $toolApi
        Write-Output 'PASS WebUI uses the Function with an empty provider and ignores legacy Table connection settings.'
    }
    if ($Suite -ne 'Tools') { Test-Models }
} finally {
    $client.Dispose()
    $listener.Stop()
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
