using Clear.CloudPlatform.WebUI.Services;

var builder = WebApplication.CreateBuilder(args);
builder.UseDownloadDefaults();
builder.Services.AddAzureDownloads(builder.Configuration);

var app = builder.Build();
app.UseAzureDownloads();
app.Run();
