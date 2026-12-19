# Clear.CloudPlatform

## 工具下载站

[ToolDownload](src/ToolDownload) 和 [WebUI](src/WebUI) 默认使用同一个 Azure Function 查询服务。**新服务器只需部署网站包，无需登录 Azure、配置读表身份、复制证书或维护 JSON 清单。** 用户刷新页面时，网站后端调用对应的公开只读接口，函数用托管身份实时查询 `toolsdownloadsa` 中的私有表。

| 页面 | Function 接口 | 何时出现新数据 |
| --- | --- | --- |
| [工具下载](http://localhost:9005/) | [GET /api/v1/tools](https://toolsdownloadsa-download-api.azurewebsites.net/api/v1/tools) | ARInspect 的 GitHub Actions 上传并校验 APK、IPA，在 `ToolReleases` 将两条记录同时上架。只上传 Blob 不会上架 |
| [模型下载](http://localhost:9005/models) | [GET /api/v1/models](https://toolsdownloadsa-download-api.azurewebsites.net/api/v1/models) | [手动上传模型到 models 容器](deploy/模型上传与部署.md) 后，独立的同步函数每分钟核对新增、替换和删除并写入 `ModelDownloads` |

表更新后，所有新版站点下次刷新即可显示变化，无需重新发布。启用 JavaScript 的前台页面每 30 秒检查一次，切回前台时也会检查。网站取得最新列表后再比较 ETag，内容未变时返回 HTTP 304。下载时网站重新查询并核对文件，随后通过 HTTP 302 跳转到公开 Blob。已下架的站内链接返回 404。

**仅上传允许公开分发的文件。** 任何人都能访问两个查询接口，查看上架工具和已收录模型的下载信息。下架记录后，持有原始 Blob 链接的人仍可访问对应文件。若要停止分发，还需处理相应的 Blob。

### 在其他 Windows 服务器运行

将其中一个 ZIP 完整解压到新目录，保留原目录以便回滚。不要把旧版 DLL、`web.config` 或 `wwwroot` 混入新目录。服务器需能通过 HTTPS 访问 `toolsdownloadsa-download-api.azurewebsites.net`，下载客户端需能通过 HTTPS 访问 `toolsdownloadsa.blob.core.windows.net`。

| 发布包 | 运行方式 |
| --- | --- |
| `tools-download-win-x64.zip` | 自带 .NET 运行时。双击 `ToolDownload.exe`，打开 [本机首页](http://localhost:9005/)。如端口被占用，运行 `.\ToolDownload.exe --urls http://localhost:9010` |
| `tools-download-framework.zip` | 在已安装 .NET 10 Hosting Bundle 的服务器上[部署到 IIS](#部署到-iis)，在 IIS 中自行指定端口 |

已有站点只需升级一次。旧的 Azure 表连接配置和站外 `reader.json` 不参与新版网站查询。请勿将任何私钥、连接字符串或身份文件放入站点目录或发布包。

### 部署到 IIS

1. 安装 .NET 10 Hosting Bundle，为站点选择独立的 64 位应用池，设置「无托管代码」，使用 `ApplicationPoolIdentity`。
2. 授予应用池对解压目录的读取和执行权限。将站点物理路径指向同时包含 `web.config`、`ToolDownload.dll` 和 `wwwroot` 的目录。
3. 在 IIS 的「绑定」中指定端口、域名和需要的 HTTPS 证书。已有站点可保留原绑定。回收应用池，直接访问站点，无需另外启动 EXE。
4. 用实际站点地址按下文验收。若需回滚，切回原目录并回收应用池。

### 本机运行与验证

从源码构建需安装 .NET 10 SDK。以下命令从仓库根目录执行。开发时可直接运行 `dotnet run --project src/ToolDownload --no-launch-profile -- --urls http://127.0.0.1:9005`。

```powershell
# 生成适合 IIS 的发布目录
.\deploy\Publish-Web.ps1
# 可选，启动本机实例
.\deploy\Start-Local.ps1 -Port 9005
# 如需生成自带运行时的独立版本
dotnet publish src/ToolDownload -c Release -r win-x64 --self-contained true -o artifacts/windows-x64
```

也可以在执行 `Publish-Web.ps1` 后双击 [Start-Website.cmd](deploy/Start-Website.cmd)。网站脚本默认使用 `artifacts\site-function`。自定义路径时，向 `Publish-Web.ps1` 传入 `-OutputPath`，再向 `Start-Local.ps1` 或 `Install-IIS.ps1` 传入相同的 `-Source`。

#### 验收与故障排查

将 `$site` 换成实际的 IIS 站点地址或 EXE 监听地址。健康检查应返回 `Healthy`，两个站内接口应返回 HTTP 200，响应头均应显示 `function`。空数组表示查询成功但没有可用条目。

```powershell
$site = 'http://localhost:9005'
Invoke-RestMethod "$site/health"
foreach ($name in 'ToolsBlocks', 'Models') {
    $r = Invoke-WebRequest -UseBasicParsing "$site/api/Attachment/$name"
    $header = if ($name -eq 'Models') { 'X-Model-Catalog' } else { 'X-Tool-Catalog' }
    Write-Output "$name HTTP $($r.StatusCode) $header=$($r.Headers[$header])"
}
```

- HTTP 503 表示查询失败。分别检查上方表格中的两个公开接口。若公开接口可用，检查站点目录、进程路径和服务器的 HTTPS 出站网络。若公开接口也失败，由维护者检查查询函数运行状态和对应表的授权。某一页查询失败时，仍可切换到另一页。
- 工具缺少新版本时，检查发布工作流是否成功写入 `ToolReleases`，并核对记录中的 `IsPublished`、`BuildNumber`、`Version`、`BlobName` 和 `FileSize`。模型缺失时参见[检查同步](deploy/模型上传与部署.md#检查同步)。
- PowerShell 7.2 及以上可执行 `.\deploy\Test-Downloads.ps1 -Port 9005` 检查本机 HTTP 站点的两个来源及 ARInspect 最新双包。加 `-Build 14` 可验证指定构建，加 `-Download` 会实际下载并校验 SHA-256，产生正常下载流量。

#### 可选的 IIS 自动安装

以下脚本会管理指定站点和绑定。需保留原有绑定时请使用上面的手动步骤。首次自动安装时，以管理员身份打开 64 位 Windows PowerShell 5.1，在发布完成后运行以下命令。

```powershell
.\deploy\Install-IIS.ps1 -Port 9005 -CheckOnly
.\deploy\Install-IIS.ps1 -Port 9005
```

`-CheckOnly` 只检查发布文件和参数。正式安装会按需启用 IIS、安装 .NET 10 Hosting Bundle，并配置 `tools-download` 应用池和站点。默认目录为 `C:\inetpub\tool_download`，只监听本机回环地址。配置 HTTPS 域名时，在两条命令中加上 `-HostName` 和 `-HttpsCertificateThumbprint`，并指定 HTTPS 端口。

#### 本机模拟和离线测试

两个项目均发布后，以下脚本会用回环地址模拟查询服务，验证版本更新、下架、下载、故障与恢复。也可单独使用 `DownloadApi__BaseUrl` 覆盖接口根地址，例如 `http://127.0.0.1:7071/api/v1/`。非回环地址必须使用 HTTPS。正式站点已内置接口地址。

```powershell
.\tests\Test-DownloadHosts.ps1 -ToolDownloadPath '<独立发布目录>' -WebUIPath '<WebUI 发布目录>'
.\tests\Test-ModelHosts.ps1 -ToolDownloadPath '<独立发布目录>' -WebUIPath '<WebUI 发布目录>'
```

## 云端维护

**普通服务器部署可跳过本节。** 以下操作仅供云端维护者使用。使用 PowerShell 7.2 或更高版本、Azure CLI 和 Node.js 22 或更高版本。先通过 `az login` 登录，再用 `az account show` 确认当前订阅。操作账号需具备相应的资源创建和角色分配权限。新建资源、函数调用、存储操作和下载流量会产生按量费用。

### 部署统一查询接口

[DownloadQueryFunction](src/DownloadQueryFunction) 使用独立的 Azure Function `toolsdownloadsa-download-api`，与模型同步任务分开部署。先确认新加坡区域 `rg-tools-download` 下已有 `toolsdownloadsa` 和两张表。若是首次搭建，先执行下方的[存储初始化](#首次初始化存储与发布身份)。

```powershell
Push-Location src/DownloadQueryFunction
npm ci --ignore-scripts
Pop-Location
.\deploy\Initialize-DownloadApi.ps1
.\deploy\Publish-DownloadApi.ps1
```

初始化脚本会在同一区域创建或核对 Flex Consumption 函数、独立托管身份及用于函数运行和部署的私有存储账户 `toolsdownloadapihost`。该身份在业务账户中只对 `ToolReleases` 和 `ModelDownloads` 两张表分别拥有 `Storage Table Data Reader`。部署后访问页面上方列出的两个公开 GET 地址，应分别返回含 `items` 数组的 JSON 对象。接口每次请求重新查表，无需提供请求参数、密钥或登录凭据。

`Publish-DownloadApi.ps1 -PackageOnly` 仅在本机执行测试并生成 ZIP。更新查询服务时无需重新发布网站，前提是接口地址和返回格式保持兼容。

### 首次初始化存储与发布身份

`Initialize-Storage.ps1` 会检查并按需创建 `tools` 容器和两张私有表。`-CreateIfMissing` 可在名称可用时新建 Standard LRS 业务存储账户。`Initialize-Identities.ps1` 为 GitHub Actions 配置发布身份，需具备创建 Entra 应用的权限。用仓库的实际 OIDC subject 替换占位值。

```powershell
$storage = .\deploy\Initialize-Storage.ps1 -Subscription '<订阅名>' -CreateIfMissing
$subject = 'repo:yunqian44@<所有者 ID>/ARInspect@<仓库 ID>:environment:tools-download'
$ids = .\deploy\Initialize-Identities.ps1 -Storage $storage -PublisherSubject $subject
```

| 云端组件 | 业务账户授权范围 |
| --- | --- |
| 统一查询函数 | 两张表各自的 `Storage Table Data Reader` |
| ARInspect 发布应用 | `ToolReleases` 的 `Storage Table Data Contributor` 和 `tools` 的 `Storage Blob Data Contributor` |
| 新版模型同步函数 | `ModelDownloads` 的 `Storage Table Data Contributor` 和 `models` 的 `Storage Blob Data Reader` |

### 部署或升级模型同步服务

**现有云端同步函数可以继续使用，无需随网站升级。** 它仍会写入 `ModelDownloads` 并兼容旧站。等所有依赖旧公开列表的站点完成迁移后，再考虑部署[新版同步函数](src/ModelCatalogFunction)。新版只更新表。

首次部署时，`-ModelAccess Blob` 允许匿名下载单个文件，`-GrantCurrentUploader` 授予当前操作用户上传模型和查看模型表的权限。只进行本地验证时可在安装依赖后运行 `Publish-ModelSync.ps1 -PackageOnly`。

```powershell
Push-Location src/ModelCatalogFunction
npm ci --ignore-scripts
Pop-Location
.\deploy\Initialize-ModelSync.ps1 -ModelAccess Blob -GrantCurrentUploader
.\deploy\Publish-ModelSync.ps1
```

### ARInspect 自动打包与上架

1. 在 [ARInspect](https://github.com/yunqian44/ARInspect) 中限制 GitHub 环境 `tools-download` 仅允许 `main` 部署。身份脚本按这个仓库的不可变 OIDC subject 建立联合身份。将环境变量 `AZURE_CLIENT_ID`、`AZURE_TENANT_ID`、`AZURE_SUBSCRIPTION_ID` 分别设为 `$ids.PublisherClientId`、`$ids.TenantId`、`$ids.SubscriptionId`。发布作业通过 OIDC 登录，无需保存 Azure 账户密钥。
2. Windows x64 构建机使用已激活的 Unity `6000.3.28f1`，安装 iOS 和 Android Build Support、OpenJDK、SDK、NDK、Build Tools 36.0.0、CMake 3.22.1 和 Git LFS。在构建账号环境中配置 `ANDROID_KEYSTORE_PATH`、`ANDROID_KEYSTORE_PASS`、`ANDROID_KEY_ALIAS`、`ANDROID_KEY_ALIAS_PASS`，使用与 1.8 相同的签名证书。签名文件和密码留在本机。
3. 运行 `.\deploy\Prepare-UnityRunner.ps1` 检查模块和签名。使用拥有仓库管理权限的账号加 `-Register` 注册带 `arinspect-unity` 标签的单次 Runner，再按输出运行 `run.cmd`。该脚本不安装常驻服务，每次任务结束后需在空目录重新注册并启动 Runner。
4. 在 ARInspect 的 `unity/ARInspect/ProjectSettings/ProjectSettings.asset` 同时递增 `bundleVersion` 和两端构建号，保持 `iPhone` 与 `AndroidBundleVersionCode` 一致，例如从 1.8 / 13 升至 1.9 / 14。推送到 `main` 且 CI 测试通过后才会启动 Unity。普通提交和 PR 不触发打包。
5. Windows 生成签名 APK 并导出 Xcode 工程，GitHub 托管的 macOS 构建机编译**未签名 IPA**，iOS 真机安装前需另行签名。双包构建成功后，发布工作流核对私有 Release 的附件、大小和 SHA-256，上传并匿名回读两个 Blob，最后通过一次 Table 事务同时上架两条记录。

回填已有版本时，在 [发布工作流](https://github.com/yunqian44/ARInspect/actions/workflows/publish-azure-storage.yml) 选择 `Run workflow` 和 `main`，填写已成功的双包构建运行 ID，例如 1.8 的 `49474158937`。该操作会公开文件，无需重新打包。对应 Android 记录的 `PartitionKey` 为 `arinspect`，`RowKey` 为 `0000000013-android`，`BlobName` 为 `arinspect/1.8/13/android/ARInspect-1.8-13.apk`。

## 现有 WebUI 与 SQL Server 兼容模式

原项目 [src/WebUI](src/WebUI) 和独立项目共用 Azure 下载流程。只有 WebUI 显式设置 `ToolStorage__Provider=SqlServer` 才会初始化 SQL。此设置只影响工具页，模型页仍通过统一查询接口获取 `ModelDownloads` 中的数据。生产环境需另提供 `ConnectionStrings__ToolBlockDatabase`。在 Windows 开发环境安装 .NET 10 SDK 和 SQL Server LocalDB 后，按以下命令临时启用 SQL 兼容模式。

```powershell
dotnet run --project src/WebUI -- --urls http://localhost:9005 --ToolStorage:Provider=SqlServer
```

打开 [本机首页](http://localhost:9005/)。SQL 模式首次启动会初始化工具库。开发环境会添加“文本统计工具” 1.0.0，点击“下载”即可保存 `text-counter.html`，用浏览器打开后可离线统计字符数和行数。其他 SQL Server 实例可通过环境变量 `ConnectionStrings__ToolBlockDatabase` 指定。

首页和 `GET /api/Attachment/ToolsBlocks` 共用工具清单。每个版本在 `dbo.ToolReleases` 中保存名称、版本、文件名与文件内容，接口返回的 `url` 可下载该条记录的附件。

生产环境的 SQL 模式需配置工具数据库连接字符串。若需启用原平台的 Azure AD 认证组件，设置 `Authentication__AzureAd__ClientId` 和 `Authentication__AzureAd__TenantId`。生产环境首次启动时清单为空，可通过向 `dbo.ToolReleases` 写入版本记录及文件内容上架工具。
