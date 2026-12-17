#requires -Version 7.2
[CmdletBinding()]
param(
    [Parameter(Mandatory)]$Storage,
    [string]$PublisherSubject,
    [string]$AzureCli = 'az'
)

$ErrorActionPreference = 'Stop'
$subscription = [guid]$Storage.SubscriptionId
$tenant = [guid]$Storage.TenantId
$scope = "/subscriptions/$subscription/resourceGroups/rg-tools-download/providers/Microsoft.Storage/storageAccounts/toolsdownloadsa"
if ($Storage.ContainerScope -ne "$scope/blobServices/default/containers/tools" -or
    $Storage.TableScope -ne "$scope/tableServices/default/tables/ToolReleases") {
    throw 'Unexpected resource scope. Pass the result of Initialize-Storage.ps1.'
}
function Invoke-IdentityAz {
    $json = & $AzureCli @args --only-show-errors -o json
    if ($LASTEXITCODE -ne 0) { throw "Azure CLI operation failed: $($args[0..2] -join ' ')" }
    if ($json) { ($json -join "`n") | ConvertFrom-Json }
}
$active = Invoke-IdentityAz account show
if ($active.id -ne $subscription -or $active.tenantId -ne $tenant) {
    throw 'Select the target subscription in Azure CLI first.'
}

# Private certificate and deployment state stay outside the website and source tree.
$folder = Join-Path $env:LOCALAPPDATA "ToolDownload\$subscription"
if (!(Test-Path -LiteralPath $folder)) {
    New-Item -ItemType Directory -Path $folder -Force | Out-Null
    $owner = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    & icacls.exe $folder /inheritance:r /grant:r "*${owner}:(OI)(CI)F" '*S-1-5-18:(OI)(CI)F' | Out-Null
    if ($LASTEXITCODE) { throw 'Cannot protect the certificate directory.' }
}
$acl = Get-Acl -LiteralPath $folder
if (!$acl.AreAccessRulesProtected -or (Get-Item -LiteralPath $folder).Attributes -band [IO.FileAttributes]::ReparsePoint) {
    throw 'A private local certificate directory is required.'
}

function Get-DownloadIdentity([string]$Name) {
    $file = Join-Path $folder "$Name.id"
    if (Test-Path -LiteralPath $file) {
        $client = [guid](Get-Content -LiteralPath $file -Raw).Trim()
        $app = Invoke-IdentityAz ad app show --id $client
        if ($app.displayName -ne $Name -or $app.appId -ne $client) { throw "Unexpected Entra application for $Name." }
    } else {
        if (Invoke-IdentityAz ad app list --display-name $Name) {
            throw "An application named $Name already exists. Verify ownership before using it."
        }
        $app = Invoke-IdentityAz ad app create --display-name $Name --sign-in-audience AzureADMyOrg
        $client = [guid]$app.appId
        Set-Content -LiteralPath $file -Value $client -NoNewline
    }
    $principal = Invoke-IdentityAz ad sp list --filter "appId eq '$client'"
    if (!$principal) { $principal = Invoke-IdentityAz ad sp create --id $client }
    if ($principal.appId -ne $client -or !$principal.id) { throw 'Missing service principal.' }
    return $principal
}
function Grant-DownloadRole($Principal, [string]$Role, [string]$Target) {
    $assigned = Invoke-IdentityAz role assignment list --scope $Target --role $Role --subscription $subscription
    if (!($assigned | Where-Object { $_.principalId -eq $Principal.id -and $_.scope -eq $Target })) {
        $null = Invoke-IdentityAz role assignment create --assignee-object-id $Principal.id `
            --assignee-principal-type ServicePrincipal --role $Role --scope $Target --subscription $subscription
    }
}

# Keep the private repository's immutable identity in the local deployment profile.
$document = Join-Path $folder 'federation.json'
if (!$PublisherSubject -and (Test-Path -LiteralPath $document)) {
    $PublisherSubject = (Get-Content -LiteralPath $document -Raw | ConvertFrom-Json).subject
}
if ($PublisherSubject -cnotmatch '\Arepo:yunqian44@[0-9]+/ARInspect@[0-9]+:environment:tools-download\z') {
    throw 'Specify -PublisherSubject with the immutable OIDC subject of the ARInspect tools-download environment.'
}
$publisher = Get-DownloadIdentity 'toolsdownloadsa-arinspect-publisher'
$federation = @{
    name = 'arinspect-tools-download'
    issuer = 'https://token.actions.githubusercontent.com'
    subject = $PublisherSubject
    audiences = @('api://AzureADTokenExchange')
}
$trust = Invoke-IdentityAz ad app federated-credential list --id $publisher.appId
if (!$trust) {
    $federation | ConvertTo-Json | Set-Content -LiteralPath $document -Encoding utf8NoBOM
    $trust = Invoke-IdentityAz ad app federated-credential create --id $publisher.appId --parameters $document
}
if (@($trust).Count -ne 1 -or $trust.subject -cne $federation.subject -or $trust.issuer -cne $federation.issuer -or
    ($trust.audiences -join ',') -cne $federation.audiences[0]) { throw 'Unexpected GitHub federation.' }
Grant-DownloadRole $publisher 'Storage Blob Data Contributor' $Storage.ContainerScope
Grant-DownloadRole $publisher 'Storage Table Data Contributor' $Storage.TableScope
Write-Host 'GitHub publisher configured for tools and ToolReleases.'

$reader = Get-DownloadIdentity 'toolsdownloadsa-table-reader'
$pem = Join-Path $folder 'reader.pem'
$publicCert = Join-Path $folder 'reader-public.pem'
if (!(Test-Path -LiteralPath $pem)) {
    $rsa = [Security.Cryptography.RSA]::Create(3072)
    try {
        $request = [Security.Cryptography.X509Certificates.CertificateRequest]::new(
            'CN=toolsdownloadsa-table-reader', $rsa, [Security.Cryptography.HashAlgorithmName]::SHA256,
            [Security.Cryptography.RSASignaturePadding]::Pkcs1)
        $now = [DateTimeOffset]::UtcNow
        $certificate = $request.CreateSelfSigned($now.AddMinutes(-10), $now.AddYears(1))
        [IO.File]::WriteAllText($pem, $certificate.ExportCertificatePem() + "`n" + $rsa.ExportPkcs8PrivateKeyPem())
        $certificate.Dispose()
    } finally { $rsa.Dispose() }
}
$cert = [Security.Cryptography.X509Certificates.X509Certificate2]::CreateFromPemFile($pem)
try {
    if (!$cert.HasPrivateKey -or $cert.NotAfter -lt (Get-Date).AddDays(7)) { throw 'Rotate the reader certificate.' }
    $keys = Invoke-IdentityAz ad app credential list --id $reader.appId --cert
    # CLI displays the SHA-1 identifier as hex. Graph can return the same bytes as Base64.
    $encoded = [Convert]::ToBase64String($cert.GetCertHash())
    if ($keys.customKeyIdentifier -notcontains $cert.Thumbprint -and $keys.customKeyIdentifier -cnotcontains $encoded) {
        [IO.File]::WriteAllText($publicCert, $cert.ExportCertificatePem())
        $null = Invoke-IdentityAz ad app credential reset --append --id $reader.appId --cert "@$publicCert"
    }
    Grant-DownloadRole $reader 'Storage Table Data Reader' $Storage.TableScope
    [pscustomobject]@{
        TenantId = $tenant
        SubscriptionId = $subscription
        PublisherClientId = $publisher.appId
        ClientId = $reader.appId
        ClientCertificatePath = $pem
        CertificateExpires = $cert.NotAfter
    }
} finally { $cert.Dispose() }
