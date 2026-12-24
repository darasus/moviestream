using System.Diagnostics;
using System.Net.Http.Json;

namespace MovieStream;

internal sealed record Episode(string SeriesID, string Series, string Label, bool First, int Season, int Number);
internal sealed record Movie(string Id, string Title, int Year, string Status, string StreamURL,
    string ThumbURL, string? PosterURL, string? BackdropURL, string? Overview, string[]? Genres,
    Episode? Episode, double Duration, double Position, bool Watched, long WatchedAt, double Progress,
    string? Error, string File)
{
    public string Name => Episode?.Series ?? Title;
    public string Details => string.Join(" · ", new[] {
        Episode?.Label, Year > 0 ? Year.ToString() : null,
        Duration > 0 ? $"{Math.Ceiling(Duration / 60)} min" : null,
        Genres is null ? null : string.Join(", ", Genres), Watched ? "Watched" : null
    }.Where(part => !string.IsNullOrEmpty(part)));
}

internal sealed class Library
{
    private static readonly HttpClient Http = new() { Timeout = TimeSpan.FromSeconds(10) };
    public Uri Base { get; }

    public Library(string address)
    {
        address = address.Trim();
        if (!address.Contains("://")) address = "http://" + address;
        var uri = new Uri(address, UriKind.Absolute);
        if (uri.Scheme is not ("http" or "https") || uri.UserInfo != "" || uri.Host == "")
            throw new FormatException("Enter the server address shown by MovieStream.");
        Base = new UriBuilder(uri.Scheme, uri.Host, uri.Scheme == "http" && uri.IsDefaultPort ? 8765 : uri.Port).Uri;
    }

    public Uri Link(string path) => new(Base, path);
    public async Task<Movie[]> List() => await Http.GetFromJsonAsync<Movie[]>(Link("/api/movies")) ?? [];
    public async Task<Movie> Get(string id) =>
        await Http.GetFromJsonAsync<Movie>(Link($"/api/movies/{id}")) ?? throw new InvalidDataException();

    public async Task Prepare(string id)
    {
        using var response = await Http.PostAsync(Link($"/api/movies/{id}/prepare"), null);
        response.EnsureSuccessStatusCode();
    }

    public async Task Clear(string id)
    {
        using var response = await Http.DeleteAsync(Link($"/api/movies/{id}/progress"));
        response.EnsureSuccessStatusCode();
    }

    public async Task Save(Movie movie, double position, bool watched)
    {
        using var response = await Http.PutAsJsonAsync(Link($"/api/movies/{movie.Id}/progress"),
            new { position, duration = movie.Duration, watched });
        response.EnsureSuccessStatusCode();
    }
}

internal sealed class LibraryHost : IDisposable
{
    private Process? child;
    public bool Running => child is { HasExited: false };
    public string? Folder { get; private set; }
    public string? Addresses { get; private set; }

    public async Task<Library> Start(string folder)
    {
        Dispose();
        var info = new ProcessStartInfo(Path.Combine(AppContext.BaseDirectory, "moviestream-server.exe"))
        {
            UseShellExecute = false, CreateNoWindow = true,
            RedirectStandardInput = true, RedirectStandardOutput = true, RedirectStandardError = true,
            ArgumentList = { "-stop-with-stdin", "-report-ready", folder }
        };
        var process = Process.Start(info) ?? throw new IOException("Unable to start MovieStream.");
        child = process;
        process.ErrorDataReceived += (_, e) => Debug.WriteLine(e.Data);
        process.BeginErrorReadLine();
        var line = await process.StandardOutput.ReadLineAsync();
        if (line is null || process.HasExited)
            throw new IOException("Check that FFmpeg and ffprobe are on PATH and port 8765 is free.");
        var words = line.Split(' ', StringSplitOptions.RemoveEmptyEntries);
        Folder = folder;
        Addresses = string.Join("    ", words.Skip(1).Select(ip => $"http://{ip}:{words[0]}"));
        return new Library($"http://127.0.0.1:{words[0]}");
    }

    public void Dispose()
    {
        Folder = Addresses = null;
        if (child is null) return;
        using var process = child;
        child = null;
        if (process.HasExited) return;
        process.StandardInput.Close();
        if (!process.WaitForExit(3000)) process.Kill(entireProcessTree: true);
    }
}
