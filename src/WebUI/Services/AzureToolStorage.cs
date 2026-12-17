using Azure.Data.Tables;
using Azure.Identity;
using Microsoft.Extensions.Diagnostics.HealthChecks;
using System.Text.RegularExpressions;

namespace Clear.CloudPlatform.WebUI.Services;

internal sealed class AzureToolStorage
{
    public static void Register(IServiceCollection services, IConfiguration configuration)
    {
        services.AddSingleton(new AzureToolStorage(configuration.GetSection("ToolStorage")));
        services.AddSingleton<IToolDownloadCatalog, AzureToolDownloadCatalog>();
        services.AddHealthChecks().AddCheck<AzureTableHealthCheck>("tool-releases", timeout: TimeSpan.FromSeconds(10));
    }

    public TableClient Table { get; }
    public Uri Container { get; }

    public AzureToolStorage(IConfigurationSection settings)
    {
        var account = settings["AccountName"] ?? "toolsdownloadsa";
        var container = settings["ContainerName"] ?? "tools";
        var table = settings["TableName"] ?? "ToolReleases";
        if (!Regex.IsMatch(account, @"\A[a-z0-9]{3,24}\z") ||
            !Regex.IsMatch(container, @"\A[a-z0-9][a-z0-9-]{1,61}[a-z0-9]\z"))
            throw new InvalidOperationException("Invalid storage account or container name.");

        var endpoint = new Uri(settings["BlobEndpoint"] ?? $"https://{account}.blob.core.windows.net");
        if ((!endpoint.IsLoopback && endpoint.Scheme != Uri.UriSchemeHttps) ||
            endpoint.Scheme is not ("http" or "https") ||
            endpoint.UserInfo.Length > 0 || endpoint.Query.Length > 0 || endpoint.Fragment.Length > 0)
            throw new InvalidOperationException("BlobEndpoint must use HTTPS or a loopback emulator URL.");
        Container = new Uri($"{endpoint.AbsoluteUri.TrimEnd('/')}/{container}/");

        // Only the private catalog requires credentials. Public file URLs never include a token.
        var connection = settings["TableConnectionString"];
        Table = !string.IsNullOrWhiteSpace(connection)
            ? new TableClient(connection, table)
            : new TableClient(new Uri($"https://{account}.table.core.windows.net"), table,
                string.IsNullOrWhiteSpace(Environment.GetEnvironmentVariable("AZURE_CLIENT_CERTIFICATE_PATH"))
                    ? new DefaultAzureCredential()
                    : new EnvironmentCredential());
    }
}

internal sealed class AzureTableHealthCheck(AzureToolStorage storage) : IHealthCheck
{
    public async Task<HealthCheckResult> CheckHealthAsync(HealthCheckContext context,
        CancellationToken cancellationToken = default)
    {
        // A one-row projection also works for an empty table and requires only query access.
        var query = storage.Table.QueryAsync<TableEntity>(maxPerPage: 1, select: ["RowKey"],
            cancellationToken: cancellationToken);
        await using var pages = query.AsPages().GetAsyncEnumerator(cancellationToken);
        await pages.MoveNextAsync();
        return HealthCheckResult.Healthy();
    }
}
