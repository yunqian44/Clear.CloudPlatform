using Clear.CloudPlatform.Data.SqlServer;
using Clear.CloudPlatform.WebUI.Models;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;

namespace Clear.CloudPlatform.WebUI.Services;

public static class ToolDownloadCatalog
{
    public const string DownloadRoute = "DownloadToolRelease";

    public static async Task<IReadOnlyList<ToolDownloadItem>> ListAsync(
        SqlServerDbContext database, IUrlHelper url, CancellationToken cancellationToken)
    {
        var releases = await database.ToolReleases.AsNoTracking()
            .OrderBy(tool => tool.Name)
            .ThenBy(tool => tool.Version)
            .ThenBy(tool => tool.Id)
            .Select(tool => new { tool.Id, tool.Name, tool.Version, tool.FileName, SizeBytes = tool.Content.Length })
            .ToListAsync(cancellationToken);

        return releases.Select(tool => new ToolDownloadItem(
            tool.Id, tool.Name, tool.Version, tool.FileName, tool.SizeBytes,
            url.RouteUrl(DownloadRoute, new { id = tool.Id })!)).ToList();
    }
}
