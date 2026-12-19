using Clear.CloudPlatform.Data.SqlServer;
using Clear.CloudPlatform.WebUI.Models;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;

namespace Clear.CloudPlatform.WebUI.Services;

internal sealed class SqlToolDownloadCatalog(SqlServerDbContext database) : IToolDownloadCatalog
{
    public async Task<ToolListing> ListAsync(IUrlHelper url, CancellationToken cancellationToken)
    {
        var releases = await database.ToolReleases.AsNoTracking()
            .OrderBy(tool => tool.Name)
            .ThenBy(tool => tool.Version)
            .ThenBy(tool => tool.Id)
            .Select(tool => new { tool.Id, tool.Name, tool.Version, tool.FileName, SizeBytes = tool.Content.Length })
            .ToListAsync(cancellationToken);

        var items = releases.Select(tool => new ToolDownloadItem(
            tool.Id, tool.Name, tool.Version, tool.FileName, tool.SizeBytes,
            url.RouteUrl("DownloadToolRelease", new { id = tool.Id })!, tool.Name)).ToList();
        return new ToolListing(items, "sql");
    }

    public async Task<IActionResult> DownloadAsync(string? toolKey, string id, CancellationToken cancellationToken)
    {
        if (toolKey != null || !Guid.TryParse(id, out var toolId)) return new NotFoundResult();

        var file = await database.ToolReleases.AsNoTracking()
            .Where(tool => tool.Id == toolId)
            .Select(tool => new { tool.FileName, tool.Content })
            .SingleOrDefaultAsync(cancellationToken);

        if (file == null) return new NotFoundResult();
        return new FileContentResult(file.Content, "application/octet-stream")
        {
            FileDownloadName = file.FileName,
            EnableRangeProcessing = true
        };
    }
}
