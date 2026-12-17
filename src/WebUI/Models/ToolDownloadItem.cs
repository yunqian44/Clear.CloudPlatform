namespace Clear.CloudPlatform.WebUI.Models;

public sealed record ToolDownloadItem(
    Guid Id, string Name, string Version, string FileName, long SizeBytes, string Url,
    string ToolKey, string Platform = "", int BuildNumber = 0, string? ReleaseNotes = null,
    string? Sha256 = null, DateTimeOffset? PublishedAt = null, bool? IsSigned = null);
