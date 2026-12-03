namespace Clear.CloudPlatform.WebUI.Models;

public sealed record ToolDownloadItem(
    Guid Id, string Name, string Version, string FileName, long SizeBytes, string Url);
