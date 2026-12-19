using Clear.CloudPlatform.WebUI.Models;
using Microsoft.AspNetCore.Mvc;
using System.Text.RegularExpressions;

namespace Clear.CloudPlatform.WebUI.Services;

internal sealed record PublishedTool(
    string Id, string ToolKey, string RowKey, string Name, string Version, string Platform, int BuildNumber,
    string FileName, long SizeBytes, string BlobName, string? ReleaseNotes, string? Sha256,
    DateTimeOffset? PublishedAt, bool? IsSigned);

internal sealed class AzureToolDownloadCatalog(DownloadFeed<PublishedTool> feed) : IToolDownloadCatalog
{
    public async Task<ToolListing> ListAsync(IUrlHelper url, CancellationToken cancellationToken)
    {
        var tools = new List<ToolDownloadItem>();
        foreach (var row in await feed.ReadAsync(cancellationToken))
        {
            if (ReadRelease(row) is not { } item) continue;
            var link = url.RouteUrl("DownloadPublishedTool", new { toolKey = row.ToolKey, id = row.RowKey });
            tools.Add(item with { Url = link! });
        }

        var ordered = tools.OrderBy(tool => tool.Name).ThenBy(tool => tool.Platform)
            .ThenByDescending(tool => tool.BuildNumber).ThenByDescending(tool => tool.PublishedAt).ToList();
        return new ToolListing(ordered, "function");
    }

    public async Task<IActionResult> DownloadAsync(string? toolKey, string id, CancellationToken cancellationToken)
    {
        var legacyId = Guid.Empty;
        if (toolKey == null ? !Guid.TryParse(id, out legacyId) : !IsKey(toolKey) || !IsKey(id))
            return new NotFoundResult();

        foreach (var row in await feed.ReadAsync(cancellationToken))
        {
            if (toolKey != null && (row.ToolKey != toolKey || row.RowKey != id)) continue;
            if (ReadRelease(row) is not { } item || (toolKey == null && item.Id != legacyId)) continue;
            return new RedirectResult(item.Url);
        }
        return new NotFoundResult();
    }

    private static bool IsKey(string? key) => key != null && Regex.IsMatch(key, @"\A[a-zA-Z0-9_-]{1,128}\z");

    private static ToolDownloadItem? ReadRelease(PublishedTool row)
    {
        if (!IsKey(row.ToolKey) || !IsKey(row.RowKey) || !Guid.TryParse(row.Id, out var id) ||
            string.IsNullOrWhiteSpace(row.Name) || string.IsNullOrWhiteSpace(row.Version) ||
            string.IsNullOrWhiteSpace(row.Platform) || row.SizeBytes <= 0 || row.BuildNumber < 0 ||
            !PublicBlob.SafePath(row.BlobName))
            return null;

        var segments = row.BlobName.Split('/');
        if (segments.Length < 2 || segments[0] != row.ToolKey || segments[^1] != row.FileName)
            return null;

        return new ToolDownloadItem(id, row.Name, row.Version, row.FileName, row.SizeBytes,
            PublicBlob.Url("tools", row.BlobName), row.ToolKey, row.Platform, row.BuildNumber,
            row.ReleaseNotes, row.Sha256, row.PublishedAt, row.IsSigned);
    }
}
