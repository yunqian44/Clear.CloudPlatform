using Clear.CloudPlatform.WebUI.Services;

var builder = WebApplication.CreateBuilder(args);
AzureToolStorage.Register(builder.Services, builder.Configuration);
builder.Services.AddControllersWithViews();

var app = builder.Build();
app.UseExceptionHandler(errors => errors.Run(async context =>
{
    context.Response.StatusCode = StatusCodes.Status503ServiceUnavailable;
    context.Response.ContentType = "text/plain; charset=utf-8";
    await context.Response.WriteAsync("工具目录暂时无法访问，请稍后重试。");
}));
app.UseHttpsRedirection();
app.UseStaticFiles();
app.MapHealthChecks("/health");
app.MapDefaultControllerRoute();
app.Run();
