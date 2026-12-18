using System.Security.Cryptography;
using System.Text.Json;
using Clear.CloudPlatform.WebUI.Models;
using Clear.CloudPlatform.WebUI.Services;
using Microsoft.AspNetCore.Mvc;
using Microsoft.Net.Http.Headers;

namespace Clear.CloudPlatform.WebUI.Controllers;

public class HomeController(IToolDownloadCatalog catalog, AzureModelCatalog models) : Controller
{
    public async Task<IActionResult> Index(CancellationToken cancellationToken)
    {
        var listing = await catalog.ListAsync(Url, cancellationToken);
        if (IsCurrent(listing, string.Empty)) return StatusCode(StatusCodes.Status304NotModified);
        return View(listing);
    }

    [HttpGet("/models")]
    public async Task<IActionResult> Models(CancellationToken cancellationToken)
    {
        var listing = await models.ListAsync(Url, cancellationToken);
        Response.Headers["X-Model-Catalog"] = listing.Source;
        if (IsCurrent(listing, listing.Source)) return StatusCode(StatusCodes.Status304NotModified);
        ViewData["Models"] = listing.Items;
        return View("Index", Array.Empty<ToolDownloadItem>());
    }

    private bool IsCurrent(object listing, string source)
    {
        // Compare all visible releases, including replacements and removals, before rendering Razor.
        var revision = Convert.ToHexString(SHA256.HashData(JsonSerializer.SerializeToUtf8Bytes(listing)));
        var etag = new EntityTagHeaderValue($"\"{revision}\"", isWeak: true);
        Response.GetTypedHeaders().ETag = etag;
        Response.Headers.CacheControl = "no-cache";
        ViewData["Revision"] = revision;
        ViewData["CatalogSource"] = source;
        return Request.GetTypedHeaders().IfNoneMatch?.Any(tag => tag.Compare(etag, useStrongComparison: false)) == true;
    }
}
