#requires -Version 7.2
[CmdletBinding()]
param(
    [string]$AzureCli = 'az',
    [string]$Group = 'rg-tools-download',
    [string]$App = 'toolsdownloadsa-model-sync',
    [ValidateSet('None','Blob')][string]$ModelAccess = 'None',
    [switch]$GrantCurrentUploader,
    [switch]$StorageOnly
)
$ErrorActionPreference = 'Stop'
$info = & $AzureCli account get-access-token --resource https://management.azure.com/ --only-show-errors -o json | ConvertFrom-Json
if (!$info.accessToken) { throw 'Login with az login and select the target subscription.' }
$sub = "/subscriptions/$($info.subscription)"
$rg = "$sub/resourceGroups/$Group"
$sa = "$rg/providers/Microsoft.Storage/storageAccounts/toolsdownloadsa"
$models = "$sa/blobServices/default/containers/models"
$table = "$sa/tableServices/default/tables/ModelDownloads"
$identity = "$rg/providers/Microsoft.ManagedIdentity/userAssignedIdentities/$App"
$plan = "$rg/providers/Microsoft.Web/serverfarms/$App"
$site = "$rg/providers/Microsoft.Web/sites/$App"
$tags = @{ workload = 'tools-download-model-sync' }
$auth = @{ Authorization = "Bearer $($info.accessToken)" }
function Invoke-ModelArm([string]$Path, [string]$Api, $Payload = $null) {
    $params = @{
        Uri = "https://management.azure.com/$($Path.TrimStart('/'))?api-version=$Api"
        Headers = $auth
        TimeoutSec = 125
    }
    if ($null -ne $Payload) {
        $params.Method = 'Put'
        $params.Body = [Text.Encoding]::UTF8.GetBytes(($Payload | ConvertTo-Json -Depth 16 -Compress))
        $params.ContentType = 'application/json'
    }
    try { Invoke-RestMethod @params }
    catch {
        if ($null -eq $Payload -and [int]$_.Exception.Response.StatusCode -eq 404) { return }
        throw
    }
}
function Get-ManagedResource([string]$Path,[string]$Api,$Payload) {
    $item = Invoke-ModelArm $Path $Api
    if ($item) {
        if ($item.tags.workload -ne $tags.workload) { throw "Resource belongs to another workload: $Path" }
        return $item
    }
    Write-Host "Creating $($Path.Split('/')[-2..-1] -join '/')"
    Invoke-ModelArm $Path $Api $Payload
}
function Set-ModelDataRole([string]$Target,[string]$Principal,[string]$Role,[string]$Kind='ServicePrincipal') {
    if (!$Principal) { throw 'A valid principal is required.' }
    $list = Invoke-ModelArm "$Target/providers/Microsoft.Authorization/roleAssignments" '2022-04-01'
    $granted = $list.value | Where-Object { $_.properties.principalId -eq $Principal } |
        ForEach-Object { $_.properties.roleDefinitionId.Split('/')[-1] }
    if ($granted -contains $roles[$Role]) { return }
    # Legacy sync identities may already have write access. Leave their assignments intact.
    if ($Role -eq 'Storage Blob Data Reader' -and
        ($granted -contains $roles['Storage Blob Data Contributor'] -or $granted -contains $roles['Storage Blob Data Owner'])) { return }
    $hash = [Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes("$Target|$Principal|$Role".ToLowerInvariant()))
    $key = [Guid]::new([byte[]]$hash[0..15])
    $props = @{ principalId = $Principal; principalType = $Kind; roleDefinitionId = "$sub/providers/Microsoft.Authorization/roleDefinitions/$($roles[$Role])" }
    $null = Invoke-ModelArm "$Target/providers/Microsoft.Authorization/roleAssignments/$key" '2022-04-01' @{ properties = $props }
    Write-Host "Assigned $Role on $($Target.Split('/')[-1]) to $Kind"
}
$roles = @{
    'Storage Blob Data Reader' = '2a2b9908-6ea1-4ae2-8e65-a410df84e7d1'
    'Storage Blob Data Contributor' = 'ba92f5b4-2d11-453d-a403-e96b0029c9fe'
    'Storage Blob Data Owner' = 'b7e6dc6d-f1e8-4753-8033-0f276bb0955b'
    'Storage Table Data Contributor' = '0a9a7e1f-b9d0-4cc4-a60d-0319b160aaa3'
    'Storage Table Data Reader' = '76199698-9eea-4c19-bc75-cec21354c6b6'
}
$storageApi = '2023-05-01'
$storage = Invoke-ModelArm $sa $storageApi
if (!$storage -or $storage.properties.provisioningState -ne 'Succeeded') { throw 'Check the subscription and toolsdownloadsa resource group.' }
$location = $storage.location
if ($ModelAccess -eq 'Blob' -and !$storage.properties.allowBlobPublicAccess) { throw 'Account blocks anonymous reads.' }
# Never expose an existing private container or repurpose a different function host.
$paths = @{'models'=$ModelAccess;'model-sync-deploy'='None';'azure-webjobs-hosts'='None';'azure-webjobs-secrets'='None'}
foreach ($name in $paths.Keys) {
    $scope = "$sa/blobServices/default/containers/$name"
    $item = Invoke-ModelArm $scope $storageApi
    if (!$item) {
        $item = Invoke-ModelArm $scope $storageApi @{properties=@{ publicAccess=$paths[$name];metadata=@{workload='tools-download-models'} }}
        Write-Host "Created $name with access $($paths[$name])"
    }
    if ($item.properties.metadata.workload -ne 'tools-download-models' -or $item.properties.publicAccess -ne $paths[$name]) {
        throw "Review existing $name container ownership and access before continuing."
    }
}
if (!(Invoke-ModelArm $table $storageApi)) {
    $null = Invoke-ModelArm $table $storageApi @{}
    Write-Host 'Created ModelDownloads'
}
$id = Get-ManagedResource $identity '2023-01-31' @{location=$location;tags=$tags}
$pidObject = $id.properties.principalId
Set-ModelDataRole $models $pidObject 'Storage Blob Data Reader'
Set-ModelDataRole $table $pidObject 'Storage Table Data Contributor'
foreach ($name in 'azure-webjobs-hosts','azure-webjobs-secrets') {
    Set-ModelDataRole "$sa/blobServices/default/containers/$name" $pidObject 'Storage Blob Data Owner'
}
Set-ModelDataRole "$sa/blobServices/default/containers/model-sync-deploy" $pidObject 'Storage Blob Data Contributor'
if ($GrantCurrentUploader) {
    $userId = & $AzureCli ad signed-in-user show --query id -o tsv --only-show-errors
    if ($LASTEXITCODE -ne 0 -or !$userId) { throw 'Cannot identify the signed-in uploader.' }
    Set-ModelDataRole $models $userId 'Storage Blob Data Contributor' 'User'
    Set-ModelDataRole $table $userId 'Storage Table Data Reader' 'User'
}
if ($StorageOnly) { return }
$webApi = '2024-11-01'
$null = Get-ManagedResource $plan $webApi @{
    location=$location;tags=$tags; kind='functionapp,linux'; sku=@{name='FC1';tier='FlexConsumption'}
    properties=@{reserved=$true}
}
$clientId = $id.properties.clientId
$settings = @(
    @{name='AzureWebJobsStorage__accountName';value='toolsdownloadsa'}
    @{name='AzureWebJobsStorage__credential';value='managedidentity'}
    @{name='AzureWebJobsStorage__clientId';value=$clientId}
    @{name='AZURE_CLIENT_ID';value=$clientId}
    @{name='FUNCTIONS_EXTENSION_VERSION';value='~4'}
)
$appConfig = @{
    runtime=@{ name='node'; version='24' }
    scaleAndConcurrency=@{ maximumInstanceCount=40; instanceMemoryMB=512 }
    deployment=@{storage=@{
        type='blobContainer'; value='https://toolsdownloadsa.blob.core.windows.net/model-sync-deploy'
        authentication=@{type='UserAssignedIdentity';userAssignedIdentityResourceId=$identity}
    }}
}
$payload = @{
    location=$location;tags=$tags;kind='functionapp,linux'
    identity=@{type='UserAssigned';userAssignedIdentities=@{$identity=@{}}}
    properties=@{
        reserved=$true;serverFarmId=$plan;httpsOnly=$true;functionAppConfig=$appConfig
        siteConfig=@{appSettings=$settings;ftpsState='Disabled';minTlsVersion='1.2'}
    }
}
$created = Get-ManagedResource $site $webApi $payload
if ($created.properties.serverFarmId -ne $plan) { throw 'Unexpected Function App plan' }
Write-Host "Function App $App ready for package deployment"
