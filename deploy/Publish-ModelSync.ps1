#requires -Version 7.2
[CmdletBinding()]
param(
    [string]$AzureCli = 'az',
    [string]$Group = 'rg-tools-download',
    [string]$App = 'toolsdownloadsa-model-sync',
    [switch]$PackageOnly
)
$ErrorActionPreference = 'Stop'
$src = (Resolve-Path "$PSScriptRoot/../src/ModelCatalogFunction").Path
$stage = (New-Item -ItemType Directory -Force -Path "$PSScriptRoot/../artifacts/models").FullName
$zip = Join-Path $stage 'sync.zip'
if (!(Test-Path -LiteralPath "$src/node_modules/@azure/functions/package.json")) {
    throw 'Run npm ci --ignore-scripts in src/ModelCatalogFunction first.'
}
Push-Location $src
try {
    node --test
    if ($LASTEXITCODE) { throw 'Function tests failed' }
    # No local settings or test data in the publish archive. Use Linux-compatible entry names.
    $files = Get-ChildItem -LiteralPath 'host.json','index.js','package.json','package-lock.json','lib','node_modules' -Recurse -File -Force
    $stream = [IO.File]::Open($zip,[IO.FileMode]::Create)
    try {
        $archive = [IO.Compression.ZipArchive]::new($stream,[IO.Compression.ZipArchiveMode]::Create)
        try {
            foreach ($file in $files) {
                $name = [IO.Path]::GetRelativePath($src,$file.FullName).Replace('\','/')
                if ($name.StartsWith('node_modules/.bin/')) { continue }
                $null = [IO.Compression.ZipFileExtensions]::CreateEntryFromFile($archive,$file.FullName,$name,[IO.Compression.CompressionLevel]::Fastest)
            }
        } finally { $archive.Dispose() }
    } finally { $stream.Dispose() }
} finally { Pop-Location }
if ($PackageOnly) { Write-Output $zip; return }
Write-Warning 'This function updates ModelDownloads only. Upgrade all websites to read the table before deploying this version.'
$workload = & $AzureCli functionapp show -g $Group -n $App --query tags.workload -o tsv --only-show-errors
if ($LASTEXITCODE -ne 0 -or $workload -ne 'tools-download-model-sync') { throw 'Unexpected Azure deployment target.' }
& $AzureCli functionapp deployment source config-zip --build-remote false -g $Group -n $App --src $zip --timeout 300 --only-show-errors -o none
if ($LASTEXITCODE -ne 0) { throw 'Deployment failed' }
Write-Host "Deployed $App"
