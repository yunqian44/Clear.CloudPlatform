#requires -Version 7.0
<#
.SYNOPSIS
    Run just the model scenarios against the shared loopback download Function.
.EXAMPLE
    ./tests/Test-ModelHosts.ps1 -ToolDownloadPath ./publish/ToolDownload -WebUIPath ./publish/WebUI
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$ToolDownloadPath,
    [Parameter(Mandatory)][string]$WebUIPath
)

& "$PSScriptRoot/Test-DownloadHosts.ps1" @PSBoundParameters -Suite Models
