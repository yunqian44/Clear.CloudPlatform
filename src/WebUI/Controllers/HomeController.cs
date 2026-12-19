using System.Security.Cryptography;
using System.Text.Json;
using Clear.CloudPlatform.WebUI.Models;
using Clear.CloudPlatform.WebUI.Services;
using Microsoft.AspNetCore.Mvc;
using Microsoft.Net.Http.Headers;

namespace Clear.CloudPlatform.WebUI.Controllers;

public class HomeController(IToolDownloadCatalog catalog, AzureModelCatalog models, ILogger<HomeController> logger) : Controller
{
    // Razor views are compiled into this assembly. Identical catalog rows can have different HTML after a deploy.
    private static readonly Guid ViewBuild = typeof(HomeController).Assembly.ManifestModule.ModuleVersionId;

    public async Task<IActionResult> Index(CancellationToken cancellationToken)
    {
        ToolListing listing;
        try
        {
            listing = await catalog.ListAsync(Url, cancellationToken);
        }
        catch (Exception ex) when (IsReadFailure(ex, cancellationToken))
        {
            // The independent model catalog must remain reachable even if the tool source fails.
            ReportUnavailable("Tool", ex);
            listing = new ToolListing([], "unavailable");
        }
        Response.Headers["X-Tool-Catalog"] = listing.Source;
        if (IsCurrent(listing, listing.Source)) return StatusCode(StatusCodes.Status304NotModified);
        return View(listing.Items);
    }

    [HttpGet("/models")]
    public async Task<IActionResult> Models(CancellationToken cancellationToken)
    {
        ModelListing listing;
        try
        {
            listing = await models.ListAsync(Url, cancellationToken);
        }
        catch (Exception ex) when (IsReadFailure(ex, cancellationToken))
        {
            ReportUnavailable("Model", ex);
            listing = new ModelListing([], "unavailable");
        }
        Response.Headers["X-Model-Catalog"] = listing.Source;
        if (IsCurrent(listing, listing.Source)) return StatusCode(StatusCodes.Status304NotModified);
        ViewData["Models"] = listing.Items;
        return View("Index", Array.Empty<ToolDownloadItem>());
    }

    private void ReportUnavailable(string subject, Exception error)
    {
        // Include the service error code for troubleshooting without logging access tokens or URLs.
        var reason = error is HttpRequestException { StatusCode: { } status }
            ? $"HTTP {(int)status}" : error.GetType().Name;
        logger.LogWarning("{Subject} listing unavailable ({Reason}). Keeping download navigation visible.", subject, reason);
        Response.StatusCode = StatusCodes.Status503ServiceUnavailable;
    }

    private static bool IsReadFailure(Exception ex, CancellationToken cancellationToken) =>
        !cancellationToken.IsCancellationRequested &&
        ex is HttpRequestException or IOException or InvalidDataException or JsonException or
            OperationCanceledException or System.Data.Common.DbException;

    private bool IsCurrent(object listing, string source)
    {
        var revision = Convert.ToHexString(SHA256.HashData(JsonSerializer.SerializeToUtf8Bytes(
            new { ViewBuild, PathBase = Request.PathBase.Value, Page = RouteData.Values["action"], listing })));
        var etag = new EntityTagHeaderValue($"\"{revision}\"", isWeak: true);
        // The open page sends its own If-None-Match. A browser navigation should always load the current HTML.
        Response.Headers.CacheControl = "no-store";
        ViewData["Revision"] = revision;
        ViewData["CatalogSource"] = source;
        if (Response.StatusCode != StatusCodes.Status200OK) return false;
        Response.GetTypedHeaders().ETag = etag;
        return Request.GetTypedHeaders().IfNoneMatch?.Any(tag => tag.Compare(etag, useStrongComparison: false)) == true;
    }
}
