#requires -Version 7.2
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Subscription,
    [string]$Group = 'rg-tools-download',
    [string]$Location = 'southeastasia',
    [string]$AzureCli = 'az',
    [switch]$CreateIfMissing
)

$ErrorActionPreference = 'Stop'
$accountName = 'toolsdownloadsa'

function Invoke-StorageAz {
    $json = & $AzureCli @args --only-show-errors -o json
    if ($LASTEXITCODE -ne 0) { throw "Azure CLI operation failed: $($args[0..1] -join ' ')" }
    if ($json) { ($json -join "`n") | ConvertFrom-Json }
}

$subscriptionInfo = Invoke-StorageAz account show --subscription $Subscription
if ($subscriptionInfo.state -ne 'Enabled') { throw 'An enabled Azure subscription is required.' }
$subId = $subscriptionInfo.id
$storage = Invoke-StorageAz storage account list --subscription $subId | Where-Object name -eq $accountName
if (-not $storage) {
    $availability = Invoke-StorageAz storage account check-name --name $accountName --subscription $subId
    if (-not $availability.nameAvailable) { throw 'The account name is unavailable in this subscription.' }
    if (-not $CreateIfMissing) { throw 'Account not found. Use -CreateIfMissing to provision it.' }
    $null = Invoke-StorageAz group create --name $Group --location $Location --subscription $subId
    $storage = Invoke-StorageAz storage account create --name $accountName --resource-group $Group `
        --location $Location --subscription $subId --sku Standard_LRS --kind StorageV2 `
        --https-only true --min-tls-version TLS1_2 --allow-blob-public-access true `
        --allow-shared-key-access false --public-network-access Enabled
}
if ($storage.kind -ne 'StorageV2' -or -not $storage.primaryEndpoints.table) {
    throw 'The target must support both Blob and Table services.'
}
if ($storage.publicNetworkAccess -eq 'Disabled' -or $storage.networkRuleSet.defaultAction -eq 'Deny') {
    throw 'The existing storage account has network restrictions. Check the allowed networks before publication.'
}

# An existing private container may contain unrelated data. Never change its access implicitly.
$base = 'https://management.azure.com' + $storage.id
$version = 'api-version=2023-05-01'
$containers = Invoke-StorageAz rest --method get --url "$base/blobServices/default/containers?$version"
if ($containers.nextLink) { throw 'Review all existing containers before configuring public access.' }
$tools = @($containers.value | Where-Object name -eq 'tools')
if ($tools.Count -and $tools[0].properties.publicAccess -ne 'Blob') {
    throw 'An existing tools container has a different access policy. Inspect its contents before changing it.'
}
if (-not $storage.allowBlobPublicAccess) {
    if ($containers.value | Where-Object { $_.properties.publicAccess -in 'Blob','Container' }) {
        throw 'Other containers have pending anonymous access policies. Review the account first.'
    }
    $null = Invoke-StorageAz storage account update --ids $storage.id --allow-blob-public-access true
}
if (-not $tools.Count) {
    $null = Invoke-StorageAz storage container-rm create --storage-account $accountName --name tools `
        --resource-group $storage.resourceGroup --subscription $subId --public-access blob
}
$containerScope = "$($storage.id)/blobServices/default/containers/tools"
$tableRoot = "$($storage.id)/tableServices/default/tables"
$tables = Invoke-StorageAz rest --method get --url "$base/tableServices/default/tables?$version"
if ($tables.nextLink) { throw 'Review all existing tables before creating download tables.' }
foreach ($tableName in 'ToolReleases','ModelDownloads') {
    $tableUrl = "https://management.azure.com$tableRoot/${tableName}?$version"
    if (-not ($tables.value | Where-Object name -eq $tableName)) {
        $null = Invoke-StorageAz rest --method put --url $tableUrl --body '{}'
    }
    $null = Invoke-StorageAz rest --method get --url $tableUrl
}
$container = Invoke-StorageAz rest --method get --url "https://management.azure.com${containerScope}?$version"
if ($container.properties.publicAccess -ne 'Blob') { throw 'Anonymous blob-only access was not applied.' }
[pscustomobject]@{
    TenantId = $subscriptionInfo.tenantId
    SubscriptionId = $subId
    TableScope = "$tableRoot/ToolReleases"
    ModelTableScope = "$tableRoot/ModelDownloads"
    ContainerScope = $containerScope
}
