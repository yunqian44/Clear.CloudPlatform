using Clear.CloudPlatform.WebUI.Services;

// The shortcut or command prompt that launched the EXE may have a different working directory.
var builder = WebApplication.CreateBuilder(new WebApplicationOptions
{
    Args = args,
    ContentRootPath = AppContext.BaseDirectory
});
builder.UseDownloadDefaults();
builder.Services.AddAzureDownloads(builder.Configuration);

var app = builder.Build();
app.UseAzureDownloads();
app.Run();
