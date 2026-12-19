#requires -Version 7.2
[CmdletBinding()]
param([string]$AzureCli = 'az')

$ErrorActionPreference = 'Stop'
$group = 'rg-tools-download'
$app = 'toolsdownloadsa-download-api'
$hostStorage = 'toolsdownloadapihost'
$workload = 'tools-download-query'
$token = & $AzureCli account get-access-token --resource https://management.azure.com/ --only-show-errors -o json | ConvertFrom-Json
if (!$token.accessToken) { throw 'Select the target subscription with Azure CLI.' }
$sub = "/subscriptions/$($token.subscription)"
$rg = "$sub/resourceGroups/$group"
$business = "$rg/providers/Microsoft.Storage/storageAccounts/toolsdownloadsa"
$runtime = "$rg/providers/Microsoft.Storage/storageAccounts/$hostStorage"
$identity = "$rg/providers/Microsoft.ManagedIdentity/userAssignedIdentities/$app"
$plan = "$rg/providers/Microsoft.Web/serverfarms/$app"
$site = "$rg/providers/Microsoft.Web/sites/$app"
$headers = @{ Authorization = "Bearer $($token.accessToken)" }
$storageApi = '2023-05-01'
$webApi = '2024-11-01'
$tags = @{ workload = $workload }

function Invoke-DownloadArm([string]$Path, [string]$Version, $Body = $null) {
    $parameters = @{
        Uri = "https://management.azure.com$($Path)?api-version=$Version"
        Headers = $headers
        TimeoutSec = 150
    }
    if ($null -ne $Body) {
        $parameters.Method = 'Put'
        $parameters.ContentType = 'application/json'
        $parameters.Body = [Text.Encoding]::UTF8.GetBytes(($Body | ConvertTo-Json -Depth 15 -Compress))
    }
    try { Invoke-RestMethod @parameters }
    catch {
        if ($null -eq $Body -and [int]$_.Exception.Response.StatusCode -eq 404) { return }
        throw
    }
}

function New-DownloadComponent([string]$Path, [string]$Version, $Body) {
    $item = Invoke-DownloadArm $Path $Version
    if (!$item) {
        Write-Host "Creating $($Path.Split('/')[-2..-1] -join '/')"
        $null = Invoke-DownloadArm $Path $Version $Body
        for ($i = 0; $i -lt 45; $i++) {
            $item = Invoke-DownloadArm $Path $Version
            if ($item -and ($item.properties.provisioningState -in 'Succeeded','Failed','Canceled' -or
                (!$item.properties.provisioningState -and $Path -ne $runtime))) { break }
            Start-Sleep -Seconds 3
        }
    }
    # Microsoft.Web uses "Southeast Asia" where Microsoft.Storage returns "southeastasia".
    if ($item.tags.workload -ne $workload -or ($item.location -replace ' ', '') -ne $location -or
        $item.properties.provisioningState -in 'Failed','Canceled') { throw "Unexpected or failed Azure resource $Path" }
    $item
}

function Grant-DownloadPermission([string]$Scope, [string]$RoleId) {
    $definition = "$sub/providers/Microsoft.Authorization/roleDefinitions/$RoleId"
    $assignments = "$Scope/providers/Microsoft.Authorization/roleAssignments"
    $grants = Invoke-DownloadArm $assignments '2022-04-01'
    if ($grants.value | Where-Object { $_.properties.principalId -eq $principal -and
        $_.properties.scope -eq $Scope -and $_.properties.roleDefinitionId -eq $definition }) { return }
    $hash = [Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes("$Scope|$principal|$RoleId".ToLowerInvariant()))
    $key = [Guid]::new([byte[]]$hash[0..15])
    $null = Invoke-DownloadArm "$assignments/$key" '2022-04-01' @{
        properties = @{principalId=$principal; principalType='ServicePrincipal'; roleDefinitionId=$definition}
    }
    Write-Host "Granted $RoleId on $($Scope.Split('/')[-1])"
}

$storage = Invoke-DownloadArm $business $storageApi
if ($storage.properties.provisioningState -ne 'Succeeded' -or $storage.location -ne 'southeastasia') {
    throw 'Select the subscription containing toolsdownloadsa in Southeast Asia.'
}
$location = $storage.location
$tables = 'ToolReleases','ModelDownloads' | ForEach-Object { "$business/tableServices/default/tables/$_" }
foreach ($table in $tables) {
    if (!(Invoke-DownloadArm $table $storageApi)) { throw "Missing $table" }
}

# Isolate the public HTTP host from the sync app's secrets, deployment packages and data.
$private = New-DownloadComponent $runtime $storageApi @{
    location=$location; tags=$tags; kind='StorageV2'; sku=@{name='Standard_LRS'}
    properties=@{supportsHttpsTrafficOnly=$true; minimumTlsVersion='TLS1_2'; allowBlobPublicAccess=$false; allowSharedKeyAccess=$false}
}
if ($private.properties.provisioningState -ne 'Succeeded' -or $private.properties.allowBlobPublicAccess -ne $false -or
    $private.properties.allowSharedKeyAccess -ne $false) { throw 'Private Function storage is not ready.' }
$mi = New-DownloadComponent $identity '2023-01-31' @{location=$location;tags=$tags}
$principal = $mi.properties.principalId
$clientId = $mi.properties.clientId
if (!$principal -or !$clientId) { throw 'The API managed identity is not ready.' }
foreach ($table in $tables) {
    Grant-DownloadPermission $table '76199698-9eea-4c19-bc75-cec21354c6b6' # Storage Table Data Reader
}
foreach ($name in 'azure-webjobs-hosts','azure-webjobs-secrets','query-deploy') {
    $container = "$runtime/blobServices/default/containers/$name"
    $item = Invoke-DownloadArm $container $storageApi
    if (!$item) { $item = Invoke-DownloadArm $container $storageApi @{properties=@{publicAccess='None'}} }
    if ($item.properties.publicAccess -ne 'None') { throw "Expected a private $name container." }
    if ($name -eq 'query-deploy') {
        Grant-DownloadPermission $container 'ba92f5b4-2d11-453d-a403-e96b0029c9fe' # Blob Data Contributor
    } else {
        Grant-DownloadPermission $container 'b7e6dc6d-f1e8-4753-8033-0f276bb0955b' # Blob Data Owner, host internals only
    }
}

$servicePlan = New-DownloadComponent $plan $webApi @{
    location=$location; tags=$tags; kind='functionapp,linux'; sku=@{name='FC1';tier='FlexConsumption'}
    properties=@{reserved=$true}
}
if ($servicePlan.sku.name -ne 'FC1') { throw 'Expected Flex Consumption.' }
$settings = @(
    @{name='AzureWebJobsStorage__accountName';value=$hostStorage}
    @{name='AzureWebJobsStorage__credential';value='managedidentity'}
    @{name='AzureWebJobsStorage__clientId';value=$clientId}
    @{name='AZURE_CLIENT_ID';value=$clientId}
    @{name='FUNCTIONS_EXTENSION_VERSION';value='~4'}
)
$function = New-DownloadComponent $site $webApi @{
    location=$location; tags=$tags; kind='functionapp,linux'
    identity=@{type='UserAssigned';userAssignedIdentities=@{$identity=@{}}}
    properties=@{
        reserved=$true; serverFarmId=$plan; httpsOnly=$true; publicNetworkAccess='Enabled'
        siteConfig=@{appSettings=$settings; ftpsState='Disabled'; minTlsVersion='1.2'}
        functionAppConfig=@{
            runtime=@{name='node';version='24'}
            scaleAndConcurrency=@{maximumInstanceCount=40;instanceMemoryMB=512}
            deployment=@{storage=@{
                type='blobContainer';value="https://$hostStorage.blob.core.windows.net/query-deploy"
                authentication=@{type='UserAssignedIdentity';userAssignedIdentityResourceId=$identity}
            }}
        }
    }
}
if ($function.properties.serverFarmId -ne $plan -or !$function.properties.httpsOnly -or
    !$function.identity.userAssignedIdentities.PSObject.Properties[$identity]) {
    throw 'Unexpected API app plan, HTTPS configuration, or managed identity.'
}
Write-Output "https://$($function.properties.defaultHostName)/api/v1/"
