using Microsoft.Extensions.Diagnostics.HealthChecks;
using System.Diagnostics.CodeAnalysis;
using System.Net;
using System.Text.Json;

namespace Clear.CloudPlatform.WebUI.Services;

internal static class AzureToolStorage
{
    private const string DefaultApi = "https://toolsdownloadsa-download-api.azurewebsites.net/api/v1/";

    public static void Register(IServiceCollection services, IConfiguration configuration, bool modelsOnly = false)
    {
        var address = configuration["DownloadApi:BaseUrl"] ?? DefaultApi;
        if (!Uri.TryCreate(address.TrimEnd('/') + "/", UriKind.Absolute, out var endpoint) ||
            (endpoint.Scheme != Uri.UriSchemeHttps && !(endpoint.IsLoopback && endpoint.Scheme == Uri.UriSchemeHttp)) ||
            endpoint.UserInfo.Length != 0 || endpoint.Query.Length != 0 || endpoint.Fragment.Length != 0)
            throw new InvalidOperationException("DownloadApi:BaseUrl must be an HTTPS endpoint or local HTTP emulator.");

        var health = services.AddHealthChecks();
        void AddFeed<T>(string path)
        {
            services.AddHttpClient<DownloadFeed<T>>("downloads-" + path, client =>
            {
                client.BaseAddress = new Uri(endpoint, path);
                client.Timeout = TimeSpan.FromSeconds(25);
                client.DefaultRequestHeaders.CacheControl = new() { NoCache = true, NoStore = true };
            }).ConfigurePrimaryHttpMessageHandler(() => new SocketsHttpHandler
            {
                AllowAutoRedirect = false,
                UseCookies = false
            });
            health.AddCheck<DownloadFeed<T>>("downloads-" + path);
        }

        AddFeed<PublishedModel>("models");
        services.AddTransient(sp => new AzureModelCatalog(sp.GetRequiredService<DownloadFeed<PublishedModel>>()));
        if (!modelsOnly)
        {
            AddFeed<PublishedTool>("tools");
            services.AddTransient<IToolDownloadCatalog, AzureToolDownloadCatalog>();
        }
    }
}

// Only the Function has a Table identity. Every request, including a conditional GET or a
// download, checks the current published rows before we can issue a 304 or a Blob redirect.
internal sealed class DownloadFeed<T>(HttpClient client) : IHealthCheck
{
    private sealed record Result(List<T>? Items);

    public async Task<List<T>> ReadAsync(CancellationToken token)
    {
        using var response = await client.GetAsync("", token);
        if (response.StatusCode != HttpStatusCode.OK)
            throw new HttpRequestException("Download query failed.", null, response.StatusCode);

        var result = await JsonSerializer.DeserializeAsync<Result>(
            await response.Content.ReadAsStreamAsync(token), JsonSerializerOptions.Web, token);
        if (result?.Items is null || result.Items.Any(item => item is null))
            throw new InvalidDataException("Invalid download query response.");
        return result.Items;
    }

    public async Task<HealthCheckResult> CheckHealthAsync(HealthCheckContext context, CancellationToken cancellationToken)
    {
        await ReadAsync(cancellationToken);
        return HealthCheckResult.Healthy();
    }
}

internal static class PublicBlob
{
    // The API supplies only a relative name. No response field can change the host or container.
    public static bool SafePath([NotNullWhen(true)] string? path) =>
        !string.IsNullOrWhiteSpace(path) && path.Length <= 1024 && !path.Any(char.IsControl)
        && path.IndexOfAny(['\\', ':', '?', '#', '%']) < 0
        && path.Split('/').All(part => part.Length != 0 && part.Trim() == part && !part.StartsWith('.'));

    public static string Url(string container, string path) =>
        $"https://toolsdownloadsa.blob.core.windows.net/{container}/" +
        string.Join("/", path.Split('/').Select(Uri.EscapeDataString));
}
