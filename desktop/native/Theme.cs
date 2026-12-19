using System.Reflection;
using System.Text.Json;
using System.Text.Json.Serialization;
using Avalonia.Media;
using Avalonia.Media.Imaging;
using Avalonia.Platform;

namespace VastMonitor;

/// <summary>A community-inspired palette plus the bundled header illustration.</summary>
public sealed class ThemeDef
{
    public string Id { get; set; } = "";
    public string Name { get; set; } = "";
    public string? Tagline { get; set; }
    public string? Inspired { get; set; }
    public string? Credit { get; set; }
    public string[] Dark { get; set; } = Array.Empty<string>();
    public string[] Light { get; set; } = Array.Empty<string>();
    /// <summary>Panel fill strength per appearance (from themes.json, derived from the wallpaper's luminance).</summary>
    public GlassPair? Glass { get; set; }

    public sealed class GlassPair
    {
        public double Dark { get; set; } = 0.55;
        public double Light { get; set; } = 0.62;
    }

    public double GlassStrength(bool light)
    {
        if (Id == "graphite") return 1;
        if (Glass == null) return light ? 0.62 : 0.55;
        return Math.Clamp(light ? Glass.Light : Glass.Dark, 0.2, 1);
    }

    Bitmap? art, bgDark, bgLight;
    bool artLoaded, bgDarkLoaded, bgLightLoaded;

    [JsonIgnore]
    public Bitmap? Art
    {
        get
        {
            if (!artLoaded) { artLoaded = true; art = LoadBitmap($"avares://VastMonitor/ThemeArt/{Id}.png"); }
            return art;
        }
    }

    public Bitmap? BackgroundArt(bool light)
    {
        if (light)
        {
            if (!bgLightLoaded) { bgLightLoaded = true; bgLight = LoadBitmap($"avares://VastMonitor/ThemeBg/{Id}-light.jpg"); }
            return bgLight;
        }
        if (!bgDarkLoaded) { bgDarkLoaded = true; bgDark = LoadBitmap($"avares://VastMonitor/ThemeBg/{Id}-dark.jpg"); }
        return bgDark;
    }

    public bool IsLightInk(bool light) => light;
    public string Hex(bool light, int i)
    {
        var values = light ? Light : Dark;
        return i < values.Length && values[i].Length >= 6 ? values[i] : (i == 2 ? "DFE0DD" : i == 1 ? "161714" : "000000");
    }
    public Color Background(bool light) => Color.Parse("#" + Hex(light, 0));
    public Color Panel(bool light) => Color.Parse("#" + Hex(light, 1));
    public Color Accent(bool light) => Color.Parse("#" + Hex(light, 2));

    static Bitmap? LoadBitmap(string uri)
    {
        try
        {
            using var stream = AssetLoader.Open(new Uri(uri));
            return new Bitmap(stream);
        }
        catch { return null; }
    }
}

public static class ThemeCatalog
{
    public static IReadOnlyList<ThemeDef> All { get; } = Load();
    public static ThemeDef Named(string? id) => All.FirstOrDefault(t => t.Id == id) ?? All[0];

    static IReadOnlyList<ThemeDef> Load()
    {
        try
        {
            using var stream = Assembly.GetExecutingAssembly().GetManifestResourceStream("VastMonitor.themes.json");
            if (stream == null) return new[] { Fallback() };
            var options = new JsonSerializerOptions { PropertyNameCaseInsensitive = true };
            var themes = JsonSerializer.Deserialize<List<ThemeDef>>(stream, options) ?? new List<ThemeDef>();
            return themes.Count > 0 ? themes : new[] { Fallback() };
        }
        catch { return new[] { Fallback() }; }
    }

    static ThemeDef Fallback() => new()
    {
        Id = "graphite", Name = "Graphite", Inspired = "Vast Monitor", Credit = "Default",
        Dark = new[] { "000000", "161714", "DFE0DD" }, Light = new[] { "E6E6E4", "F3F4F2", "161714" }
    };
}
