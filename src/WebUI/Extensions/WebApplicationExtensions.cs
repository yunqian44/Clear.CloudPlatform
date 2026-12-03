using Clear.CloudPlatform.Data.SqlServer;

namespace Clear.CloudPlatform.WebUI;

public static class WebApplicationExtensions
{
    public static async Task<StartupInitResult> InitStartUp(this IHost host)
    {
        using var scope = host.Services.CreateScope();
        var services = scope.ServiceProvider;
        var context = services.GetRequiredService<SqlServerDbContext>();
        try
        {
            var environment = services.GetRequiredService<IWebHostEnvironment>();
            await ToolReleaseDatabase.InitializeAsync(context, environment.IsDevelopment());
            return StartupInitResult.None;
        }
        catch (Exception ex)
        {
            services.GetRequiredService<ILogger<Program>>().LogError(ex, "Could not initialize the tools database.");
            return await context.Database.CanConnectAsync()
                ? StartupInitResult.DatabaseSetupFail
                : StartupInitResult.DatabaseConnectionFail;
        }
    }
}

public enum StartupInitResult
{
    None = 0,
    DatabaseConnectionFail = 1,
    DatabaseSetupFail = 2
}
