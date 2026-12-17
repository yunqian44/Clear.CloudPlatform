using Clear.CloudPlatform.WebUI.Services;
using Microsoft.AspNetCore.Mvc;

namespace Clear.CloudPlatform.WebUI.Controllers;

public class HomeController(IToolDownloadCatalog catalog) : Controller
{
    public async Task<IActionResult> Index(CancellationToken cancellationToken)
    {
        return View(await catalog.ListAsync(Url, cancellationToken));
    }
}
