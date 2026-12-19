using Clear.CloudPlatform.WebUI.Models;
using Microsoft.AspNetCore.Mvc;

namespace Clear.CloudPlatform.WebUI.Services;

public sealed record ToolListing(IReadOnlyList<ToolDownloadItem> Items, string Source);

public interface IToolDownloadCatalog
{
    Task<ToolListing> ListAsync(IUrlHelper url, CancellationToken cancellationToken);
    Task<IActionResult> DownloadAsync(string? toolKey, string id, CancellationToken cancellationToken);
}
