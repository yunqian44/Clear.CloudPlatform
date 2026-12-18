using Clear.CloudPlatform.WebUI.Models;
using Microsoft.AspNetCore.Mvc;
using System.Net;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;

namespace Clear.CloudPlatform.WebUI.Services;

internal static class ModelServices
{
    internal static void AddModelDownloads(this IServiceCollection services)
    {
        services.AddHttpClient("model-files", client =>
        {
            client.Timeout = TimeSpan.FromSeconds(12);
            client.MaxResponseContentBufferSize = 4 * 1024 * 1024;
        }).ConfigurePrimaryHttpMessageHandler(() => new HttpClientHandler
        {
            AllowAutoRedirect = false,
            UseCookies = false
        });
        services.AddSingleton<AzureModelCatalog>();
    }
}

public sealed record ModelListing(IReadOnlyList<ModelDownloadItem> Items, string Source);

public sealed class AzureModelCatalog
{
    private sealed record Entry(string Name, string BlobName, string ETag);
    private sealed record Catalog(int Schema, List<Entry>? Items);
    private sealed record Snapshot(Dictionary<string, Entry> Entries, string Source);

    private readonly Uri _container;
    private readonly IHttpClientFactory _clients;
    private readonly ILogger<AzureModelCatalog> _logger;
    private readonly object _gate = new();
    private Task<Snapshot>? _refresh;
    private Dictionary<string, Entry>? _latest;
    private bool _offline;

    public AzureModelCatalog(IConfiguration settings, IHttpClientFactory clients, ILogger<AzureModelCatalog> logger)
    {
        _clients = clients;
        _logger = logger;
        var endpoint = new Uri(settings["ModelStorage:BlobEndpoint"] ?? "https://toolsdownloadsa.blob.core.windows.net");
        if (endpoint.Scheme != Uri.UriSchemeHttps && !(endpoint.IsLoopback && endpoint.Scheme == Uri.UriSchemeHttp)
            || endpoint.UserInfo.Length != 0 || endpoint.Query.Length != 0 || endpoint.Fragment.Length != 0)
            throw new InvalidOperationException("Model storage requires a clean HTTPS origin or loopback emulator.");
        _container = new Uri(endpoint.AbsoluteUri.TrimEnd('/') + "/models/");
    }

    public async Task<ModelListing> ListAsync(IUrlHelper url, CancellationToken token)
    {
        var snapshot = await ReadAsync(token);
        var items = new List<ModelDownloadItem>();
        foreach (var (id, item) in snapshot.Entries)
        {
            // The public model link never contains credentials or a caller-controlled file path.
            var link = url.RouteUrl("DownloadModel", new { id, v = Hash(item.ETag)[..16] });
            items.Add(new ModelDownloadItem(item.Name, link!));
        }
        return new ModelListing(items, snapshot.Source);
    }

    public async Task<IActionResult> DownloadAsync(string id, CancellationToken token)
    {
        if (id.Length != 64 || !id.All(Uri.IsHexDigit)) return new NotFoundResult();
        var snapshot = await ReadAsync(token);
        if (snapshot.Source != "live") return new StatusCodeResult(StatusCodes.Status503ServiceUnavailable);
        if (!snapshot.Entries.TryGetValue(id, out var entry)) return new NotFoundResult();

        var path = string.Join("/", entry.BlobName.Split('/').Select(Uri.EscapeDataString));
        return new RedirectResult(new Uri(_container, path).AbsoluteUri + "?v=" + Hash(entry.ETag)[..16]);
    }

    private Task<Snapshot> ReadAsync(CancellationToken token)
    {
        lock (_gate)
        {
            if (_refresh is null || _refresh.IsCompleted)
                _refresh = FetchAsync();
            return _refresh.WaitAsync(token);
        }
    }

    private async Task<Snapshot> FetchAsync()
    {
        try
        {
            using var client = _clients.CreateClient("model-files");
            using var request = new HttpRequestMessage(HttpMethod.Get, new Uri(_container, "catalog/v1.json"));
            request.Headers.CacheControl = new() { NoCache = true };
            using var response = await client.SendAsync(request);
            if (response.StatusCode is HttpStatusCode.Unauthorized or HttpStatusCode.Forbidden
                or HttpStatusCode.NotFound or HttpStatusCode.Gone)
                _latest = null;
            response.EnsureSuccessStatusCode();
            var catalog = JsonSerializer.Deserialize<Catalog>(await response.Content.ReadAsByteArrayAsync(), JsonSerializerOptions.Web);
            if (catalog is not { Schema: 1, Items: not null }) throw new InvalidDataException();
            var entries = new Dictionary<string, Entry>(StringComparer.Ordinal);
            foreach (var row in catalog.Items)
            {
                if (row is null || string.IsNullOrWhiteSpace(row.Name) || row.Name.Any(char.IsControl)
                    || string.IsNullOrWhiteSpace(row.ETag) || !SafePath(row.BlobName)
                    || !entries.TryAdd(Hash(row.BlobName), row))
                    throw new InvalidDataException("Invalid model entry.");
            }
            _latest = entries; // An empty catalog is also authoritative.
            _offline = false;
            return new Snapshot(entries, "live");
        }
        catch (Exception ex) when (ex is HttpRequestException or IOException or InvalidDataException or JsonException or OperationCanceledException)
        {
            if (!_offline) _logger.LogWarning("Model catalog unavailable ({Reason}). Will retry on the next request.",
                ex is HttpRequestException http ? http.StatusCode?.ToString() : ex.GetType().Name);
            _offline = true;
            return _latest == null ? new Snapshot([], "unavailable") : new Snapshot(_latest, "cached");
        }
    }

    private static bool SafePath(string? path) =>
        !string.IsNullOrWhiteSpace(path) && path.Length <= 1024 && !path.Any(char.IsControl)
        && !path.StartsWith("catalog/", StringComparison.OrdinalIgnoreCase)
        && path.IndexOfAny(['\\', ':', '?', '#', '%']) < 0
        && path.Split('/').All(part => part.Length != 0 && part.Trim() == part && !part.StartsWith('.'));

    private static string Hash(string value) =>
        Convert.ToHexStringLower(SHA256.HashData(Encoding.UTF8.GetBytes(value)));
}
