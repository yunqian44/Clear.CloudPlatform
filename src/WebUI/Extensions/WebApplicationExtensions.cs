using Clear.CloudPlatform.Data.SqlServer;

namespace Clear.CloudPlatform.WebUI;

public static class WebApplicationExtensions
{
    public static async Task<bool> TryInitializeSqlAsync(this WebApplication app)
    {
        await using var scope = app.Services.CreateAsyncScope();
        try
        {
            var context = scope.ServiceProvider.GetRequiredService<SqlServerDbContext>();
            await ToolReleaseDatabase.InitializeAsync(context, app.Environment.IsDevelopment());
            return true;
        }
        catch (Exception ex)
        {
            app.Logger.LogError(ex, "Could not initialize the SQL Server tools database.");
            return false;
        }
    }
}
