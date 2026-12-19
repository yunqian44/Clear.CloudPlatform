using Clear.CloudPlatform.WebUI.Models;
using Clear.CloudPlatform.WebUI.Services;
using Microsoft.AspNetCore.Mvc;

namespace Clear.CloudPlatform.WebUI.Controllers;

[ApiController]
[ResponseCache(NoStore = true, Location = ResponseCacheLocation.None)]
[Route("api/[controller]")]
public class AttachmentController(IToolDownloadCatalog catalog, AzureModelCatalog models) : ControllerBase
{
    [HttpGet("Models")]
    public async Task<IActionResult> Models(CancellationToken cancellationToken)
    {
        var listing = await models.ListAsync(Url, cancellationToken);
        Response.Headers["X-Model-Catalog"] = listing.Source;
        return Ok(listing.Items);
    }

    [HttpGet("Models/{id}/download", Name = "DownloadModel")]
    public Task<IActionResult> DownloadModel(string id, CancellationToken cancellationToken) =>
        models.DownloadAsync(id, cancellationToken);

    [HttpGet("ToolsBlocks")]
    [ProducesResponseType(typeof(IReadOnlyList<ToolDownloadItem>), StatusCodes.Status200OK)]
    public async Task<IActionResult> ToolsBlocks(CancellationToken cancellationToken)
    {
        var listing = await catalog.ListAsync(Url, cancellationToken);
        Response.Headers["X-Tool-Catalog"] = listing.Source;
        return Ok(listing.Items);
    }

    [HttpGet("ToolsBlocks/{id:guid}/download", Name = "DownloadToolRelease")]
    [HttpGet("ToolsBlocks/{toolKey}/{id}/download", Name = "DownloadPublishedTool")]
    public Task<IActionResult> Download([FromRoute] string id, [FromRoute] string? toolKey,
        CancellationToken cancellationToken)
    {
        return catalog.DownloadAsync(toolKey, id, cancellationToken);
    }
}
