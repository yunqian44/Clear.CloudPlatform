using Clear.CloudPlatform.Auth;
using Clear.CloudPlatform.Data.SqlServer;
using Clear.CloudPlatform.WebUI.Controllers;
using Clear.CloudPlatform.WebUI.Filters;
using Clear.CloudPlatform.WebUI.Services;
using FluentValidation.AspNetCore;
using MediatR;
using Microsoft.AspNetCore.Mvc.ApplicationModels;

namespace Clear.CloudPlatform.WebUI;

public class Startup(IConfiguration configuration)
{
    private readonly bool _useAzure = configuration["ToolStorage:Provider"] switch
    {
        "AzureStorage" => true,
        null or "SqlServer" => false,
        _ => throw new InvalidOperationException("ToolStorage:Provider must be AzureStorage or SqlServer.")
    };

    public void ConfigureServices(IServiceCollection services)
    {
        if (_useAzure)
        {
            AzureToolStorage.Register(services, configuration);
        }
        else
        {
            services.AddSqlServerStorage(configuration.GetConnectionString("ToolBlockDatabase")
                ?? throw new InvalidOperationException("ConnectionStrings:ToolBlockDatabase is required."));
            services.AddScoped<IToolDownloadCatalog, SqlToolDownloadCatalog>();
            services.AddHealthChecks().AddDbContextCheck<SqlServerDbContext>();
        }

        var useIdentity = !_useAzure && !string.IsNullOrWhiteSpace(configuration["Authentication:AzureAd:ClientId"]);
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

    public void Configure(IApplicationBuilder app, IWebHostEnvironment env)
    {
        if (env.IsDevelopment())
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
        app.UseEndpoints(endpoints =>
        {
            endpoints.MapRazorPages();
            if (Program.InitResult != StartupInitResult.None)
            {
                endpoints.MapGet("/", () => Results.Problem("Tool database initialization failed.", statusCode: 503));
                return;
            }
            endpoints.MapControllerRoute("default", "{controller=home}/{action=Index}/{id?}");
        });
    }

    private sealed class DownloadControllersOnly : IApplicationModelConvention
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
}
