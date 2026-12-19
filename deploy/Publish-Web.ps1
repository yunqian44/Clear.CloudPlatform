[CmdletBinding()]
param(
    [string]$OutputPath
)

$ErrorActionPreference = 'Stop'
if (!$OutputPath) { $OutputPath = Join-Path $PSScriptRoot '..\artifacts\site-function' }
Push-Location (Join-Path $PSScriptRoot '..')
try {
    if ((Test-Path -LiteralPath $OutputPath) -and (Get-ChildItem -LiteralPath $OutputPath -Force -Recurse | Where-Object {
        $_.Attributes -band [IO.FileAttributes]::ReparsePoint -or $_.Name -match '^(appsettings.*|reader|identities|catalog\.v1)\.json$|^key-.*\.xml$|^Azure\.(Identity|Data\.Tables)\.dll$|\.(pfx|p12|pem|key|env)$'
    })) {
        throw 'Use a fresh -OutputPath. The previous directory contains configuration, credentials, stale data or links.'
    }
    dotnet publish src/ToolDownload/ToolDownload.csproj -c Release -o $OutputPath --nologo
    if ($LASTEXITCODE -ne 0) { throw 'Download site publish failed.' }
    foreach ($file in 'ToolDownload.dll', 'web.config', 'wwwroot/css/downloads.css', 'wwwroot/js/downloads.js') {
        if (-not (Test-Path -LiteralPath (Join-Path $OutputPath $file))) { throw "Publish missing $file" }
    }
    Write-Output (Resolve-Path -LiteralPath $OutputPath).Path
}
finally {
    Pop-Location
}
