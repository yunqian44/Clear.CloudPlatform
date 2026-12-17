using Clear.CloudPlatform.WebUI.Models;
using Microsoft.AspNetCore.Mvc;

namespace Clear.CloudPlatform.WebUI.Services;

public interface IToolDownloadCatalog
{
    Task<IReadOnlyList<ToolDownloadItem>> ListAsync(IUrlHelper url, CancellationToken cancellationToken);
    Task<IActionResult> DownloadAsync(string? toolKey, string id, CancellationToken cancellationToken);
}
