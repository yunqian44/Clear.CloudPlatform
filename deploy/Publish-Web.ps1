[CmdletBinding()]
param(
    [string]$OutputPath
)

$ErrorActionPreference = 'Stop'
if (!$OutputPath) { $OutputPath = Join-Path $PSScriptRoot '..\artifacts\site' }
Push-Location (Join-Path $PSScriptRoot '..')
try {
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
