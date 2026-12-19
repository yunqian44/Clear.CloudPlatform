#requires -Version 7.2
[CmdletBinding()]
param([string]$AzureCli = 'az', [switch]$PackageOnly)

$ErrorActionPreference = 'Stop'
$source = (Resolve-Path "$PSScriptRoot/../src/DownloadQueryFunction").Path
$stage = (New-Item -ItemType Directory -Force -Path "$PSScriptRoot/../artifacts/download-api").FullName
$zip = Join-Path $stage 'query.zip'
if (!(Test-Path -LiteralPath "$source/node_modules/@azure/functions/package.json")) {
    throw 'Run npm ci --ignore-scripts in src/DownloadQueryFunction.'
}

Push-Location $source
try {
    node --test
    if ($LASTEXITCODE) { throw 'Query function tests failed.' }
    $entries = Get-ChildItem -LiteralPath 'host.json','index.js','package.json','package-lock.json','lib','node_modules' -Recurse -File -Force
    $out = [IO.File]::Open($zip, [IO.FileMode]::Create)
    try {
        $archive = [IO.Compression.ZipArchive]::new($out, [IO.Compression.ZipArchiveMode]::Create)
        try {
            foreach ($entry in $entries) {
                $path = [IO.Path]::GetRelativePath($source,$entry.FullName).Replace('\','/')
                if ($path.StartsWith('node_modules/.bin/')) { continue }
                if ($entry.LinkType -or $entry.Name -match '^(\.env.*|reader\.json|local\.settings\.json)$|\.(pem|pfx|key|p12)$') {
                    throw "Unexpected file in Function package: $path"
                }
                $null = [IO.Compression.ZipFileExtensions]::CreateEntryFromFile($archive,$entry.FullName,$path,[IO.Compression.CompressionLevel]::Fastest)
            }
        } finally { $archive.Dispose() }
    } finally { $out.Dispose() }
} finally { Pop-Location }
if ($PackageOnly) { Write-Output $zip; return }

$group = 'rg-tools-download'
$app = 'toolsdownloadsa-download-api'
$workload = & $AzureCli functionapp show -g $group -n $app --query tags.workload -o tsv --only-show-errors
if ($LASTEXITCODE -or $workload -ne 'tools-download-query') { throw 'Unexpected query function target.' }
& $AzureCli functionapp deployment source config-zip --build-remote false -g $group -n $app --src $zip --timeout 300 --only-show-errors -o none
if ($LASTEXITCODE) { throw 'Query API deployment failed.' }
Write-Host "Deployed $app"
