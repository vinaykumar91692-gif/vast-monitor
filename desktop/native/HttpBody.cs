using System.Net.Http;

namespace VastMonitor;

/// <summary>Bounded response reads: HttpClient's buffered reads hold an arbitrarily large body in memory.</summary>
public static class HttpBody
{
    public const int DefaultLimit = 12_000_000;

    public static async Task<byte[]> ReadBytesAsync(HttpContent content, int limit = DefaultLimit)
    {
        if (content.Headers.ContentLength is long declared && declared > limit)
            throw new InvalidDataException("The response was too large.");
        await using var stream = await content.ReadAsStreamAsync();
        using var buffer = new MemoryStream();
        var chunk = new byte[64 * 1024];
        int read;
        while ((read = await stream.ReadAsync(chunk)) > 0)
        {
            if (buffer.Length + read > limit) throw new InvalidDataException("The response was too large.");
            buffer.Write(chunk, 0, read);
        }
        return buffer.ToArray();
    }

    public static async Task<string> ReadTextAsync(HttpContent content, int limit = DefaultLimit)
    {
        var bytes = await ReadBytesAsync(content, limit);
        return System.Text.Encoding.UTF8.GetString(bytes);
    }
}
