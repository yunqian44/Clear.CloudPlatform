using System.ComponentModel.DataAnnotations;
using System.ComponentModel.DataAnnotations.Schema;
using Microsoft.EntityFrameworkCore;

namespace Clear.CloudPlatform.Data.Entities;

[Table("ToolReleases", Schema = "dbo")]
[Index(nameof(Name), nameof(Version), IsUnique = true)]
public class ToolRelease
{
    public Guid Id { get; set; }

    [MaxLength(160)]
    public string Name { get; set; } = string.Empty;

    [MaxLength(64)]
    public string Version { get; set; } = string.Empty;

    [MaxLength(255)]
    public string FileName { get; set; } = string.Empty;

    public byte[] Content { get; set; } = Array.Empty<byte>();
}
