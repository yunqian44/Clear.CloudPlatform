using Clear.CloudPlatform.WebUI.Services;

namespace Clear.CloudPlatform.WebUI;

public class Program
{
    public static async Task Main(string[] args)
    {
        var builder = WebApplication.CreateBuilder(args);
        builder.UseDownloadDefaults();
        var startup = new Startup(builder.Configuration);
        startup.ConfigureServices(builder.Services);
        var app = builder.Build();
        await startup.ConfigureAsync(app);
        await app.RunAsync();
    }
}
