# Clear.CloudPlatform
Interface standardization platform

## 本地运行工具下载页

在已安装 .NET 6 SDK 和 SQL Server LocalDB 的 Windows 电脑上，可从仓库根目录启动应用。

```powershell
dotnet run --project src/WebUI
```

打开 [本机首页](http://localhost:9005/)。首次启动会初始化工具库。开发环境会添加“文本统计工具” 1.0.0，点击“下载”即可保存 `text-counter.html`，用浏览器打开后可离线统计字符数和行数。其他 SQL Server 实例可通过环境变量 `ConnectionStrings__ToolBlockDatabase` 指定。

首页和 `GET /api/Attachment/ToolsBlocks` 共用工具清单。每个版本在 `dbo.ToolReleases` 中保存名称、版本、文件名与文件内容，接口返回的 `url` 可下载该条记录的附件。

生产环境使用现有的 Azure AD 认证配置。部署时需设置 `Authentication__AzureAd__ClientId` 和 `Authentication__AzureAd__TenantId`，以及工具数据库连接字符串。生产环境首次启动时清单为空，可通过向 `dbo.ToolReleases` 写入版本记录及文件内容上架工具。
