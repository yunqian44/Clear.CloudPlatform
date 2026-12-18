# Clear.CloudPlatform
Interface standardization platform

## 工具下载站

### 模型下载

见 [手动上传模型与部署说明](deploy/模型上传与部署.md)。访问 `/models` 或在下载中心切换到「模型下载」。网站匿名读取 `models/catalog/v1.json`，无需登录 Azure。Azure Function 每分钟核对一次 `models` 下的文件，同步私有表 `ModelDownloads` 和公开清单。工具的 GitHub Actions 工作流与此流程相互独立。

同步服务仅需部署一次。以下命令面向云端维护者，使用有管理权限的 Azure CLI 登录，在目标订阅已存在 `rg-tools-download/toolsdownloadsa` 的前提下执行。新建时 `-ModelAccess Blob` 允许公开下载文件，脚本遇到权限不符合预期的已有容器会停止。部署使用托管身份，按用量计费。模型变更无需重复执行。

```powershell
Push-Location src/ModelCatalogFunction
npm ci --ignore-scripts
Pop-Location
.\deploy\Initialize-ModelSync.ps1 -ModelAccess Blob -GrantCurrentUploader
.\deploy\Publish-ModelSync.ps1
```

使用 Node.js 22 或更新版本运行 `node --test` 可验证同步逻辑。两个网站发布完成后，运行 `.\tests\Test-ModelHosts.ps1 -ToolDownloadPath <独立发布目录> -WebUIPath <WebUI发布目录>` 即可离线测试网站读取、ETag 和下载行为。

### 工具下载

独立项目 [src/ToolDownload](src/ToolDownload) 在本地 Windows 服务器上运行，使用 .NET 10。网站从 Azure Table 读取清单，按工具和平台展示最新版与历史版本。点击下载时，服务器复查上架状态并返回 HTTP 302，浏览器直接从 Blob 下载文件。网站无需安装 SQL Server，访客无需登录。

以下命令从仓库根目录运行，构建需要 .NET 10 SDK。默认地址 [http://127.0.0.1:9005/](http://127.0.0.1:9005/) 仅供本机访问。Kestrel 和 IIS 同时运行时请使用不同端口。

### 在其他服务器上使用同一份下载清单

从 `main` 分支拉取完整仓库。独立站复用 `src/WebUI` 下的控制器、视图和静态资源。已有 `toolsdownloadsa` 时跳过下方的首次初始化，在新服务器上为网站配置有 `ToolReleases` 表读取权限的身份即可。服务器无需安装 Unity 或注册 GitHub Runner。

在 Windows 上使用证书启动时，将以下参数替换为该服务器的只读应用配置。证书需包含私钥，放在网站和仓库目录之外，限制文件访问权限。

```powershell
.\deploy\Publish-Web.ps1
.\deploy\Start-Local.ps1 -TenantId '<租户 ID>' -ClientId '<网站只读应用 ID>' -ClientCertificatePath 'C:\secure\reader.pem'
```

各服务器共用 `tools` 容器和 `ToolReleases` 表。发布流程成功写入清单后，刷新各站点首页即可查看新版本。网站代码更新则需要分别重新部署。

### 首次初始化存储与访问权限

在 PowerShell 7.2 或更高版本中登录 Azure CLI，确认目标订阅后运行初始化脚本。若账户不存在且名称可用，`-CreateIfMissing` 会在新加坡区域的 `rg-tools-download` 资源组创建 `toolsdownloadsa`，使用 Standard LRS，存储、操作和出站流量按用量计费。首次配置发布身份时，使用 ARInspect 仓库的实际 OIDC subject 替换下方的占位值。已初始化的电脑可省略 `-PublisherSubject`，脚本会读取本地的 `federation.json`。

```powershell
az login
$storage = .\deploy\Initialize-Storage.ps1 -Subscription '<订阅名>' -CreateIfMissing
$subject = 'repo:yunqian44@<所有者 ID>/ARInspect@<仓库 ID>:environment:tools-download'
$identities = .\deploy\Initialize-Identities.ps1 -Storage $storage -PublisherSubject $subject
```

身份脚本要求 Azure CLI 当前订阅与目标一致，且账号有创建 Entra 应用和分配角色的权限。它为 ARInspect 仓库的 GitHub 发布环境创建联合身份，为本机网站生成有效期一年的只读应用证书。私钥与应用 ID 保存在运行脚本的 Windows 用户目录 `%LOCALAPPDATA%\ToolDownload\<订阅 ID>`，只有证书公钥上传到 Entra。到期前需更新证书。脚本会拒绝接管同名的未知应用。若命令行未安装到 PATH，可在两个脚本上加 `-AzureCli (Resolve-Path .\artifacts\azure-cli\bin\az.cmd).Path` 指向已解压的 Azure CLI。

| 使用者 | 作用域 | 权限 |
| --- | --- | --- |
| 下载站的 Microsoft Entra 应用 | 私有表 `ToolReleases` | `Storage Table Data Reader` |
| ARInspect 发布工作流的独立 Entra 应用 | 表 `ToolReleases` | `Storage Table Data Contributor` |
| 同一发布应用 | 容器 `tools` | `Storage Blob Data Contributor` |
| 下载者 | `tools` 中的单个 Blob | 匿名读取，不能匿名列出容器内容 |

**只向 `tools` 上传允许公开分发的文件。** 任何获得直链的人都能下载，即使网站仅限本机访问。将表中 `IsPublished` 改为 `false` 会隐藏条目并使站内下载地址返回 404。要让公开直链也失效，还需移除对应 Blob。

### 本机运行与验证

使用拥有表查询权限的开发账号登录 Azure CLI，在新的 PowerShell 窗口运行独立项目。默认通过 `DefaultAzureCredential` 访问表。指定 `AZURE_CLIENT_CERTIFICATE_PATH` 后，则用该证书与 `AZURE_TENANT_ID`、`AZURE_CLIENT_ID` 认证。

```powershell
$env:ASPNETCORE_ENVIRONMENT = 'Development'
dotnet run --project src/ToolDownload --urls http://127.0.0.1:9005
```

如需本机模拟，在 Azurite 启用默认端口的 Blob 与 Table 服务，创建允许匿名读取单个 Blob 的 `tools` 容器和 `ToolReleases` 表。启动网站前在同一终端设置以下变量。切换回 Azure 时使用新终端，避免沿用模拟器配置。

```powershell
$env:ToolStorage__TableConnectionString = 'UseDevelopmentStorage=true'
$env:ToolStorage__BlobEndpoint = 'http://127.0.0.1:10000/devstoreaccount1'
```

1. 访问 [健康检查](http://127.0.0.1:9005/health)，返回 `Healthy` 表示可以查询表。空表也可通过检查。
2. 对照 [清单 API](http://127.0.0.1:9005/api/Attachment/ToolsBlocks) 和首页。每个已发布版本按平台分别记录，`url` 指向站内下载接口。
3. 下载一个文件，用 `Get-FileHash -Algorithm SHA256 -LiteralPath 文件路径` 对照页面摘要，并核对实际字节数与 API 的 `sizeBytes`。

正式站点可用 PowerShell 7.2 以上运行 `.\deploy\Test-Downloads.ps1`。默认检查 ARInspect Build 13 的双包、跳转域名和文件大小。加入 `-Download` 后会从 Azure 读取两个完整文件，按表中 SHA-256 校验，产生正常下载流量。可用 `-Build` 指定其他已上架的构建号。

### 部署到 IIS

运行 `.\deploy\Publish-Web.ps1` 将独立站发布到 `artifacts\site`。在 PowerShell 7 中将上一步的身份信息保存到本地。文件包含应用 ID 与证书路径，不含证书内容。

```powershell
$identities | ConvertTo-Json | Set-Content -LiteralPath .\artifacts\identities.json
```

在当前电脑上，保存配置并发布后可以直接双击 [Start-Website.cmd](deploy/Start-Website.cmd) 启动独立站点。它使用当前用户的证书访问真实 Azure Table，默认监听 `127.0.0.1:9005`，不安装服务。注销或重启后需再次启动。如改用下方 IIS 部署，请先停止同端口的独立站点。

用 **64 位管理员 Windows PowerShell 5.1** 运行以下命令。

```powershell
$ids = Get-Content -Raw .\artifacts\identities.json | ConvertFrom-Json
$site = @{
    TenantId = $ids.TenantId
    ClientId = $ids.ClientId
    ClientCertificatePath = $ids.ClientCertificatePath
}
.\deploy\Install-IIS.ps1 @site -CheckOnly
.\deploy\Install-IIS.ps1 @site
```

`-CheckOnly` 仅检查发布目录和参数。正式安装会按需启用 IIS、安装 .NET 10 Hosting Bundle，为 `tools-download` 配置独立应用程序池和站点。默认部署目录为 `C:\inetpub\tool_download`。如需通过域名访问，在两条命令中都加入 `-HostName` 和 `-HttpsCertificateThumbprint`，指定已解析的域名和本机个人证书存储中匹配的 HTTPS 证书指纹，默认使用 443 端口。仅在本机联调时可用 `-UseAzurite` 替换 `@site`。

没有管理员权限时，可在发布后使用 `.\deploy\Start-Local.ps1 @site` 或 `.\deploy\Start-Local.ps1 -UseAzurite` 在独立进程中运行本站，默认仅监听 `127.0.0.1:9005`，加 `-CheckOnly` 可仅预检发布文件、参数和端口。

### ARInspect 自动打包与上架

1. 在 [ARInspect](https://github.com/yunqian44/ARInspect) 中限制 GitHub 环境 `tools-download` 仅允许 `main` 部署。身份脚本按这个仓库的不可变 OIDC subject 建立联合身份。将环境变量 `AZURE_CLIENT_ID`、`AZURE_TENANT_ID`、`AZURE_SUBSCRIPTION_ID` 分别设为 `$ids.PublisherClientId`、`$ids.TenantId`、`$ids.SubscriptionId`。发布作业通过 OIDC 登录，无需保存 Azure 账户密钥。
2. Windows x64 构建机使用已激活的 Unity `6000.3.28f1`，安装 iOS 和 Android Build Support、OpenJDK、SDK、NDK、Build Tools 36.0.0、CMake 3.22.1 和 Git LFS。在构建账号环境中配置 `ANDROID_KEYSTORE_PATH`、`ANDROID_KEYSTORE_PASS`、`ANDROID_KEY_ALIAS`、`ANDROID_KEY_ALIAS_PASS`，使用与 1.8 相同的签名证书。签名文件和密码留在本机。
3. 运行 `.\deploy\Prepare-UnityRunner.ps1` 检查模块和签名。使用拥有仓库管理权限的账号加 `-Register` 注册带 `arinspect-unity` 标签的单次 Runner，再按输出运行 `run.cmd`。该脚本不安装常驻服务，每次任务结束后需在空目录重新注册并启动 Runner。
4. 在 ARInspect 的 `unity/ARInspect/ProjectSettings/ProjectSettings.asset` 同时递增 `bundleVersion` 和两端构建号，保持 `iPhone` 与 `AndroidBundleVersionCode` 一致，例如从 1.8 / 13 升至 1.9 / 14。推送到 `main` 且 CI 测试通过后才会启动 Unity。普通提交和 PR 不触发打包。
5. Windows 生成签名 APK 并导出 Xcode 工程，GitHub 托管的 macOS 构建机编译**未签名 IPA**，iOS 真机安装前需另行签名。双包构建成功后，发布工作流核对私有 Release 的附件、大小和 SHA-256，上传并匿名回读两个 Blob，最后通过一次 Table 事务同时上架两条记录。

回填已有版本时，在 [发布工作流](https://github.com/yunqian44/ARInspect/actions/workflows/publish-azure-storage.yml) 选择 `Run workflow` 和 `main`，填写已成功的双包构建运行 ID，例如 1.8 的 `49474158937`。该操作会公开文件，无需重新打包。对应 Android 记录的 `PartitionKey` 为 `arinspect`，`RowKey` 为 `0000000013-android`，`BlobName` 为 `arinspect/1.8/13/android/ARInspect-1.8-13.apk`。

## 现有 WebUI 与 SQL Server 兼容模式

原项目 [src/WebUI](src/WebUI) 默认使用 SQL Server。Windows 开发环境安装 .NET 10 SDK 和 SQL Server LocalDB 后运行以下命令。如需使用同一套 Azure 清单，可在启动前将 `ToolStorage__Provider` 设为 `AzureStorage`，此时跳过 SQL 初始化。

```powershell
dotnet run --project src/WebUI --urls http://localhost:9005
```

打开 [本机首页](http://localhost:9005/)。SQL 模式首次启动会初始化工具库。开发环境会添加“文本统计工具” 1.0.0，点击“下载”即可保存 `text-counter.html`，用浏览器打开后可离线统计字符数和行数。其他 SQL Server 实例可通过环境变量 `ConnectionStrings__ToolBlockDatabase` 指定。

首页和 `GET /api/Attachment/ToolsBlocks` 共用工具清单。每个版本在 `dbo.ToolReleases` 中保存名称、版本、文件名与文件内容，接口返回的 `url` 可下载该条记录的附件。

生产环境的 SQL 模式需配置工具数据库连接字符串。若需启用原平台的 Azure AD 认证组件，设置 `Authentication__AzureAd__ClientId` 和 `Authentication__AzureAd__TenantId`。生产环境首次启动时清单为空，可通过向 `dbo.ToolReleases` 写入版本记录及文件内容上架工具。
