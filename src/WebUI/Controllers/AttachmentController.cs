using Clear.CloudPlatform.WebUI.Models;
using Clear.CloudPlatform.WebUI.Services;
using Microsoft.AspNetCore.Mvc;

namespace Clear.CloudPlatform.WebUI.Controllers;

[ApiController]
[Route("api/[controller]")]
public class AttachmentController(IToolDownloadCatalog catalog) : ControllerBase
{
    [HttpGet("ToolsBlocks")]
    [ProducesResponseType(typeof(IReadOnlyList<ToolDownloadItem>), StatusCodes.Status200OK)]
    public async Task<IActionResult> ToolsBlocks(CancellationToken cancellationToken)
    {
        return Ok(await catalog.ListAsync(Url, cancellationToken));
    }

    [HttpGet("ToolsBlocks/{id:guid}/download", Name = "DownloadToolRelease")]
    [HttpGet("ToolsBlocks/{toolKey}/{id}/download", Name = "DownloadPublishedTool")]
    public Task<IActionResult> Download([FromRoute] string id, [FromRoute] string? toolKey,
        CancellationToken cancellationToken)
    {
        return catalog.DownloadAsync(toolKey, id, cancellationToken);
    }
}
