using Clear.CloudPlatform.Data.SqlServer;
using Clear.CloudPlatform.WebUI.Services;
using Microsoft.AspNetCore.Mvc;

namespace Clear.CloudPlatform.WebUI.Controllers;

public class HomeController : Controller
{
    private readonly SqlServerDbContext _database;

    public HomeController(SqlServerDbContext database)
    {
        _database = database;
    }

    public async Task<IActionResult> Index(CancellationToken cancellationToken)
    {
        return View(await ToolDownloadCatalog.ListAsync(_database, Url, cancellationToken));
    }
}
