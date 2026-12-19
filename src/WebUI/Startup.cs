using Clear.CloudPlatform.Auth;
using Clear.CloudPlatform.Data.SqlServer;
using Clear.CloudPlatform.WebUI.Filters;
using Clear.CloudPlatform.WebUI.Services;
using FluentValidation.AspNetCore;
using MediatR;

namespace Clear.CloudPlatform.WebUI;

public class Startup(IConfiguration configuration)
{
    // Older Visual Studio publishes contain a LocalDB connection but no provider.
    // Only an explicit opt-in may enable database creation and schema updates.
    private readonly bool _useAzure = configuration["ToolStorage:Provider"]?.Trim() switch
    {
        null or "" or "AzureStorage" => true,
        "SqlServer" => false,
        _ => throw new InvalidOperationException("ToolStorage:Provider must be AzureStorage or SqlServer.")
    };

    public void ConfigureServices(IServiceCollection services)
    {
        if (_useAzure)
        {
            services.AddAzureDownloads(configuration);
            return;
        }

        services.AddSqlServerStorage(configuration.GetConnectionString("ToolBlockDatabase")
            ?? throw new InvalidOperationException("ConnectionStrings:ToolBlockDatabase is required for SqlServer."));
        services.AddScoped<IToolDownloadCatalog, SqlToolDownloadCatalog>();
        AzureToolStorage.Register(services, configuration, modelsOnly: true);
        services.AddHealthChecks().AddDbContextCheck<SqlServerDbContext>();
        var useIdentity = !string.IsNullOrWhiteSpace(configuration["Authentication:AzureAd:ClientId"]);
        if (useIdentity)
        {
            services.AddMediatR(typeof(Startup));
            services.AddToolsAuthenticaton(configuration);
        }
        else
        {
            services.AddAuthentication();
        }

        services.AddHttpContextAccessor();
        services.AddControllersWithViews(options =>
        {
            options.Filters.Add<ApiExceptionFilterAttribute>();
            if (!useIdentity) options.Conventions.Add(new DownloadControllersOnly());
        }).AddFluentValidation(options => options.AutomaticValidationEnabled = false);
        services.AddRazorPages();
    }

    public async Task ConfigureAsync(WebApplication app)
    {
        if (_useAzure)
        {
            app.UseAzureDownloads();
            return;
        }

        var initialized = await app.TryInitializeSqlAsync();
        if (app.Environment.IsDevelopment())
        {
            app.UseDeveloperExceptionPage();
        }
        else
        {
            app.UseExceptionHandler("/Error");
            app.UseHsts();
        }

        app.UseHealthChecks("/health");
        app.UseHttpsRedirection();
        app.UseStaticFiles();
        app.UseRouting();
        app.UseAuthentication();
        app.UseAuthorization();
        app.MapRazorPages();
        if (!initialized)
        {
            app.MapGet("/", () => Results.Problem("SQL Server 工具库初始化失败。请联系管理员检查数据库配置。",
                statusCode: StatusCodes.Status503ServiceUnavailable));
            return;
        }
        app.MapDefaultControllerRoute();
    }
}
