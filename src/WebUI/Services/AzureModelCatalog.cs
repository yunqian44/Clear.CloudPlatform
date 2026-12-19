using Clear.CloudPlatform.WebUI.Models;
using Microsoft.AspNetCore.Mvc;
using System.Security.Cryptography;
using System.Text;

namespace Clear.CloudPlatform.WebUI.Services;

public sealed record ModelListing(IReadOnlyList<ModelDownloadItem> Items, string Source);
internal sealed record PublishedModel(string Id, string Name, string BlobName, string Revision);

public sealed class AzureModelCatalog
{
    private readonly DownloadFeed<PublishedModel> _feed;
    internal AzureModelCatalog(DownloadFeed<PublishedModel> feed) => _feed = feed;

    public async Task<ModelListing> ListAsync(IUrlHelper url, CancellationToken token)
    {
        var items = new List<ModelDownloadItem>();
        foreach (var model in await _feed.ReadAsync(token))
        {
            if (!IsValid(model)) continue;
            var link = url.RouteUrl("DownloadModel", new { id = model.Id, v = model.Revision });
            items.Add(new ModelDownloadItem(model.Name, link!));
        }
        return new ModelListing(items.OrderBy(item => item.Name, StringComparer.OrdinalIgnoreCase).ToList(), "function");
    }

    public async Task<IActionResult> DownloadAsync(string id, CancellationToken token)
    {
        if (id.Length != 64 || !id.All(Uri.IsHexDigit)) return new NotFoundResult();
        var models = await _feed.ReadAsync(token);
        var model = models.FirstOrDefault(row => row.Id == id && IsValid(row));
        if (model == null) return new NotFoundResult();
        return new RedirectResult(PublicBlob.Url("models", model.BlobName) + "?v=" + model.Revision);
    }

    // The sync function keys models by their exact UTF-8 path. A replacement changes the revision.
    private static bool IsValid(PublishedModel model) =>
        !string.IsNullOrWhiteSpace(model.Name) && !model.Name.Any(char.IsControl) &&
        PublicBlob.SafePath(model.BlobName) && !model.BlobName.StartsWith("catalog/", StringComparison.OrdinalIgnoreCase) &&
        model.Id == Convert.ToHexStringLower(SHA256.HashData(Encoding.UTF8.GetBytes(model.BlobName))) &&
        model.Revision is { Length: 16 } && model.Revision.All(Uri.IsHexDigit);
}
