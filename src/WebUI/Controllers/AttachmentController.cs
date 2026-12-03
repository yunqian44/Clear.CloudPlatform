using Clear.CloudPlatform.Data.SqlServer;
using Clear.CloudPlatform.WebUI.Models;
using Clear.CloudPlatform.WebUI.Services;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;

namespace Clear.CloudPlatform.WebUI.Controllers;

[ApiController]
[Route("api/[controller]")]
public class AttachmentController : ControllerBase
{
    private readonly SqlServerDbContext _database;

    public AttachmentController(SqlServerDbContext database)
    {
        _database = database;
    }

    [HttpGet("ToolsBlocks")]
    [ProducesResponseType(typeof(IReadOnlyList<ToolDownloadItem>), StatusCodes.Status200OK)]
    public async Task<IActionResult> ToolsBlocks(CancellationToken cancellationToken)
    {
        return Ok(await ToolDownloadCatalog.ListAsync(_database, Url, cancellationToken));
    }

    [HttpGet("ToolsBlocks/{id:guid}/download", Name = ToolDownloadCatalog.DownloadRoute)]
    public async Task<IActionResult> Download(Guid id, CancellationToken cancellationToken)
    {
        var file = await _database.ToolReleases.AsNoTracking()
            .Where(tool => tool.Id == id)
            .Select(tool => new { tool.FileName, tool.Content })
            .SingleOrDefaultAsync(cancellationToken);

        if (file is null) return NotFound();

        return File(file.Content, "application/octet-stream", file.FileName, enableRangeProcessing: true);
    }
}
