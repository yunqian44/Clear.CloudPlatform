using Azure.Data.Tables;
using Clear.CloudPlatform.WebUI.Models;
using Microsoft.AspNetCore.Mvc;
using System.Text.RegularExpressions;

namespace Clear.CloudPlatform.WebUI.Services;

internal sealed class AzureToolDownloadCatalog(AzureToolStorage storage, ILogger<AzureToolDownloadCatalog> logger)
    : IToolDownloadCatalog
{
    public async Task<IReadOnlyList<ToolDownloadItem>> ListAsync(IUrlHelper url, CancellationToken cancellationToken)
    {
        var tools = new List<ToolDownloadItem>();
        await foreach (var row in storage.Table.QueryAsync<TableEntity>(
            "IsPublished eq true", cancellationToken: cancellationToken))
        {
            if (ReadRelease(row) is not { } item) continue;
            var link = url.RouteUrl("DownloadPublishedTool", new { toolKey = row.PartitionKey, id = row.RowKey });
            tools.Add(item with { Url = link! });
        }

        return tools.OrderBy(tool => tool.Name).ThenBy(tool => tool.Platform)
            .ThenByDescending(tool => tool.BuildNumber).ThenByDescending(tool => tool.PublishedAt).ToList();
    }

    public async Task<IActionResult> DownloadAsync(string? toolKey, string id, CancellationToken cancellationToken)
    {
        TableEntity? row = null;
        if (toolKey != null)
        {
            if (!IsKey(toolKey) || !IsKey(id)) return new NotFoundResult();
            var result = await storage.Table.GetEntityIfExistsAsync<TableEntity>(
                toolKey, id, cancellationToken: cancellationToken);
            if (result.HasValue) row = result.Value;
        }
        else if (Guid.TryParse(id, out var guid))
        {
            // Existing bookmarks use a GUID, while current links resolve directly by both table keys.
            var filter = TableClient.CreateQueryFilter($"Id eq {guid.ToString()} and IsPublished eq true");
            await foreach (var match in storage.Table.QueryAsync<TableEntity>(filter, cancellationToken: cancellationToken))
            {
                row = match;
                break;
            }
        }

        if (row == null || ReadRelease(row) is not { } release) return new NotFoundResult();
        return new RedirectResult(release.Url);
    }

    private static bool IsKey(string key) => Regex.IsMatch(key, @"\A[a-zA-Z0-9_-]{1,128}\z");

    private ToolDownloadItem? ReadRelease(TableEntity row)
    {
        try
        {
            if (row.GetBoolean("IsPublished") != true || !IsKey(row.PartitionKey) || !IsKey(row.RowKey) ||
                !Guid.TryParse(row.GetString("Id"), out var id) ||
                string.IsNullOrWhiteSpace(row.GetString("ToolName")) ||
                string.IsNullOrWhiteSpace(row.GetString("Version")) ||
                string.IsNullOrWhiteSpace(row.GetString("Platform")) ||
                !row.TryGetValue("FileSize", out var size) || size is not (long or int) || Convert.ToInt64(size) <= 0)
                return null;

            // Treat BlobName as relative path segments, never as a user-supplied URI or a query string.
            var segments = (row.GetString("BlobName") ?? "").Split('/');
            if (segments.Length < 2 || segments[0] != row.PartitionKey ||
                segments[^1] != row.GetString("FileName") ||
                segments.Any(part => part is "" or "." or ".." || part.Contains('\\')))
                return null;

            var path = string.Join("/", segments.Select(Uri.EscapeDataString));
            var blobUrl = new Uri(storage.Container, path).AbsoluteUri;
            return new ToolDownloadItem(id, row.GetString("ToolName"), row.GetString("Version"),
                row.GetString("FileName"), Convert.ToInt64(size), blobUrl, row.PartitionKey,
                row.GetString("Platform"), row.GetInt32("BuildNumber") ?? 0, row.GetString("ReleaseNotes"),
                row.GetString("SHA256"), row.GetDateTimeOffset("PublishedAt"), row.GetBoolean("IsSigned"));
        }
        catch (InvalidOperationException)
        {
            // An incorrectly typed property in one row must not take the whole catalog offline.
            logger.LogWarning("Invalid metadata in tool release {Partition}/{Row}", row.PartitionKey, row.RowKey);
            return null;
        }
    }
}
