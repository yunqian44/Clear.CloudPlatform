using Clear.CloudPlatform.WebUI.Controllers;
using Microsoft.AspNetCore.Mvc.ApplicationModels;

namespace Clear.CloudPlatform.WebUI.Services;

// Both Visual Studio entry points must expose the same public routes and data source.
internal static class AzureToolSite
{
    public static void UseDownloadDefaults(this WebApplicationBuilder builder)
    {
        // Only a directly launched executable needs a default URL. IIS owns its bindings.
        if (string.IsNullOrWhiteSpace(builder.Configuration[WebHostDefaults.ServerUrlsKey]) &&
            string.IsNullOrEmpty(builder.Configuration["HTTP_PORTS"]) &&
            string.IsNullOrEmpty(builder.Configuration["HTTPS_PORTS"]) &&
            string.IsNullOrEmpty(Environment.GetEnvironmentVariable("APP_POOL_ID")) &&
            string.IsNullOrEmpty(Environment.GetEnvironmentVariable("ASPNETCORE_PORT")))
        {
            builder.WebHost.UseUrls("http://localhost:9005");
        }
    }

    public static void AddAzureDownloads(this IServiceCollection services, IConfiguration configuration)
    {
        AzureToolStorage.Register(services, configuration);
        services.AddControllersWithViews(options => options.Conventions.Add(new DownloadControllersOnly()));
    }

    public static void UseAzureDownloads(this WebApplication app)
    {
        app.UseExceptionHandler(errors => errors.Run(async context =>
        {
            context.Response.StatusCode = StatusCodes.Status503ServiceUnavailable;
            context.Response.ContentType = "text/plain; charset=utf-8";
            context.Response.Headers.CacheControl = "no-store";
            await context.Response.WriteAsync("下载服务暂时无法访问，请联系管理员检查下载查询接口和网络。");
        }));
        app.UseHttpsRedirection();
        app.UseStaticFiles();
        app.MapHealthChecks("/health");
        app.MapDefaultControllerRoute();
    }
}

internal sealed class DownloadControllersOnly : IApplicationModelConvention
{
    public void Apply(ApplicationModel application)
    {
        foreach (var controller in application.Controllers.ToArray())
        {
            var type = controller.ControllerType.AsType();
            if (type != typeof(HomeController) && type != typeof(AttachmentController))
                application.Controllers.Remove(controller);
        }
    }
}
