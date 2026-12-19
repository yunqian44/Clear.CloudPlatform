#requires -Version 7.2
[CmdletBinding()]
param(
    [ValidateRange(1,65535)][int]$Port = 9005,
    [ValidateRange(1,2100000000)][int]$Build,
    [switch]$Download
)

$ErrorActionPreference = 'Stop'
$origin = "http://127.0.0.1:$Port"
$health = (Invoke-RestMethod "$origin/health" -TimeoutSec 30).Trim()
if ($health -ne 'Healthy') { throw 'Unhealthy site. Check connectivity to the download API.' }
$items = Invoke-RestMethod "$origin/api/Attachment/ToolsBlocks" -TimeoutSec 30 -ResponseHeadersVariable toolHeaders
$models = Invoke-RestMethod "$origin/api/Attachment/Models" -TimeoutSec 30 -ResponseHeadersVariable modelHeaders
if ($toolHeaders['X-Tool-Catalog'] -cnotcontains 'function' -or $modelHeaders['X-Model-Catalog'] -cnotcontains 'function') {
    throw 'Both download lists must use the live Azure Function.'
}
if ($models -isnot [array]) { throw 'Expected a model list.' }
Write-Host "Both Azure Function endpoints are reachable. Found $($models.Count) models."
$releases = @($items | Where-Object { $_.toolKey -ceq 'arinspect' })
if (!$releases.Count) { throw 'No published ARInspect releases.' }
if (!$PSBoundParameters.ContainsKey('Build')) {
    $Build = ($releases | Measure-Object -Property buildNumber -Maximum).Maximum
}
$files = @($releases | Where-Object { $_.buildNumber -eq $Build })
if ($files.Count -ne 2 -or $files.platform -cnotcontains 'iOS' -or $files.platform -cnotcontains 'Android' -or
    $files[0].version -cne $files[1].version) { throw "Missing ARInspect pair for build $Build." }
$handler = [Net.Http.HttpClientHandler]::new()
$handler.AllowAutoRedirect = $false
$client = [Net.Http.HttpClient]::new($handler)
$client.Timeout = [TimeSpan]::FromMinutes(5)
try {
    foreach ($file in $files) {
        $os = $file.platform.ToLowerInvariant()
        $extension = if ($os -eq 'android') { 'apk' } else { 'ipa' }
        $name = "ARInspect-$($file.version)-$Build.$extension"
        $expected = "https://toolsdownloadsa.blob.core.windows.net/tools/arinspect/$($file.version)/$Build/$os/$name"
        $link = '/api/Attachment/ToolsBlocks/arinspect/{0:D10}-{1}/download' -f $Build,$os
        if ($file.version -notmatch '^\d+\.\d+$' -or $file.url -cne $link -or $file.fileName -cne $name -or
            $file.sizeBytes -le 0 -or $file.sha256 -notmatch '^[a-f0-9]{64}$') { throw "Bad metadata: $name" }
        $redirect = $client.GetAsync("$origin$link").GetAwaiter().GetResult()
        try {
            if ($redirect.StatusCode -ne 302 -or $redirect.Headers.Location.AbsoluteUri -cne $expected) {
                throw "Unexpected redirect for $name."
            }
        } finally { $redirect.Dispose() }
        $request = [Net.Http.HttpRequestMessage]::new([Net.Http.HttpMethod]::Head, $expected)
        $response = $client.Send($request, [Net.Http.HttpCompletionOption]::ResponseHeadersRead)
        try {
            # Anonymous Azure responses can omit Content-Disposition. The verified URL already ends with the file name.
            $dispositionName = $response.Content.Headers.ContentDisposition.FileName
            if ($response.StatusCode -ne 200 -or $response.Content.Headers.ContentLength -ne $file.sizeBytes -or
                ($dispositionName -and $dispositionName.Trim('"') -cne $name)) {
                throw "Unexpected public file headers: $name"
            }
        } finally { $response.Dispose(); $request.Dispose() }
        if ($Download) {
            # Limit the whole transfer, including slow or stalled response bodies.
            $temp = [IO.Path]::GetTempFileName()
            try {
                & curl.exe --disable --fail --silent --show-error --max-time 300 --speed-limit 1000 --speed-time 40 `
                    --proto '=https' --output $temp $expected
                if ($LASTEXITCODE -or (Get-Item -LiteralPath $temp).Length -ne $file.sizeBytes -or
                    (Get-FileHash -LiteralPath $temp -Algorithm SHA256).Hash -ne $file.sha256) {
                    throw "Download incomplete or SHA-256 mismatch: $name"
                }
            } finally { Remove-Item -LiteralPath $temp -Force }
        }
        [pscustomobject]@{ File = $name; Bytes = $file.sizeBytes; HttpStatus = '302 -> 200'; HashChecked = [bool]$Download }
    }
} finally { $client.Dispose() }
