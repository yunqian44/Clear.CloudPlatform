using Microsoft.Data.SqlClient;
using Microsoft.EntityFrameworkCore;
using Microsoft.EntityFrameworkCore.Infrastructure;
using Microsoft.EntityFrameworkCore.Storage;

namespace Clear.CloudPlatform.Data.SqlServer;

public static class ToolReleaseDatabase
{
    public static Task InitializeAsync(SqlServerDbContext context, bool seedSample)
    {
        var database = context.Database;
        var creator = context.GetService<IRelationalDatabaseCreator>();

        return database.CreateExecutionStrategy().ExecuteAsync(async () =>
        {
            if (!await creator.ExistsAsync())
            {
                try
                {
                    await creator.CreateAsync();
                }
                catch (SqlException ex) when (ex.Number == 1801)
                {
                    // A concurrent application start already created this database.
                }
            }

            await using var transaction = await database.BeginTransactionAsync();
            await database.ExecuteSqlRawAsync(@"
                DECLARE @result int;
                EXEC @result = sys.sp_getapplock @Resource = 'Clear.CloudPlatform.ToolsSchema',
                    @LockMode = 'Exclusive', @LockOwner = 'Transaction', @LockTimeout = 20000;
                IF @result < 0 THROW 51000, 'Could not acquire the tools schema lock.', 1;");

            if (!await creator.HasTablesAsync())
            {
                await creator.CreateTablesAsync();
            }
            else
            {
                // Existing installations used EnsureCreated and have no migration history.
                await database.ExecuteSqlRawAsync(@"
                    IF OBJECT_ID(N'dbo.ToolReleases', N'U') IS NULL
                    BEGIN
                        CREATE TABLE dbo.ToolReleases (
                            Id uniqueidentifier NOT NULL CONSTRAINT PK_ToolReleases PRIMARY KEY,
                            Name nvarchar(160) NOT NULL,
                            Version nvarchar(64) NOT NULL,
                            FileName nvarchar(255) NOT NULL,
                            Content varbinary(max) NOT NULL
                        );
                        CREATE UNIQUE INDEX IX_ToolReleases_Name_Version ON dbo.ToolReleases(Name, Version);
                    END;");
            }

            if (seedSample)
            {
                await SeedSampleAsync(database);
            }
            await transaction.CommitAsync();
        });
    }

    private static async Task SeedSampleAsync(DatabaseFacade database)
    {
        var id = new Guid("555e0e95-4ea0-49b7-b8ae-a1a20fa3f636");
        const string name = "文本统计工具";
        const string version = "1.0.0";
        const string fileName = "text-counter.html";
        using var resource = typeof(ToolReleaseDatabase).Assembly
            .GetManifestResourceStream("Clear.CloudPlatform.Samples.text-counter.html")
            ?? throw new InvalidOperationException("The sample download is missing from the assembly.");
        using var buffer = new MemoryStream();
        await resource.CopyToAsync(buffer);
        await database.ExecuteSqlInterpolatedAsync($@"
            IF NOT EXISTS (SELECT 1 FROM dbo.ToolReleases WHERE Id = {id} OR (Name = {name} AND Version = {version}))
                INSERT INTO dbo.ToolReleases (Id, Name, Version, FileName, Content)
                VALUES ({id}, {name}, {version}, {fileName}, {buffer.ToArray()});");
    }
}
