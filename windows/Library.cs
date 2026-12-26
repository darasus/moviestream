using System.Net.Http.Json;
using System.Text.Json.Serialization;

namespace MovieStream;

internal sealed record Episode(string SeriesID, string Series, string Label, bool First, int Season,
    int Number, int Count, long LatestAdded);

internal sealed record Movie(string Id, string Title, int Year, string Status, string StreamURL,
    string ThumbURL, string? PosterURL, string? BackdropURL, string? Overview, string[]? Genres,
    Episode? Episode, double Duration, double Position, bool Watched, long WatchedAt, double Progress,
    string? Error, string File, long Added, long Size, string? Format, string? Plan, string? TrailerURL,
    double Rating, string? Tagline, int QueuePosition, int RemainingSeconds, bool ManualMatch)
{
    public string Name => Episode?.Series ?? Title;
    public long Recent => Episode?.LatestAdded ?? Added;
    public string Runtime => Join(Year > 0 ? Year.ToString() : null, Time(Duration));
    public string Details => Join(Runtime, Genres == null ? null : string.Join(", ", Genres),
        Rating > 0 ? $"★ {Rating:0.0}" : null);
    public string Remaining => Position > 0 && Duration > Position ? $"{Time(Duration - Position)} left" : "";
    public string Preparation => Status switch
    {
        "ready" => "",
        "queued" when QueuePosition > 0 => $"Queue position  {QueuePosition}",
        "preparing" => Join($"Preparing  {Progress:P0}", RemainingSeconds > 0 ? $"About {Time(RemainingSeconds)} left" : null),
        "failed" => Error ?? "Preparation failed",
        _ => "Waiting to prepare"
    };

    public static string Join(params string?[] parts) =>
        string.Join("   ·   ", parts.Where(s => !string.IsNullOrWhiteSpace(s)));

    private static string Time(double seconds)
    {
        if (seconds <= 0) return "";
        if (seconds < 60) return $"{Math.Ceiling(seconds)} sec";
        var minutes = (int)Math.Round(seconds / 60);
        if (minutes % 60 == 0) return $"{minutes / 60} h";
        return minutes >= 60 ? $"{minutes / 60} h {minutes % 60} min" : $"{minutes} min";
    }

    public bool Matches(string query, string filter)
    {
        if (filter == "In Progress" && Position <= 0 ||
            filter == "Watched" && (!Watched || Position > 0) ||
            filter == "Unwatched" && (Watched || Position > 0)) return false;
        if (GroupSeries(query, filter)) return Episode!.First;
        return query == "" || Join(Name, Title, File, Details, Episode?.Label)
            .Contains(query, StringComparison.OrdinalIgnoreCase);
    }

    public bool GroupSeries(string query, string filter) =>
        filter == "All" && Episode is { Count: > 1 } series &&
        series.Series.Contains(query, StringComparison.OrdinalIgnoreCase);
}

internal sealed record Storage(long Bytes, int Copies, bool Automatic);
internal sealed record Match(int Id, string Title, [property:JsonPropertyName("release_date")] string? Date);

internal sealed class Library
{
    private static readonly HttpClient Http = new(new HttpClientHandler { AllowAutoRedirect = false })
        { Timeout = TimeSpan.FromSeconds(45) };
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

    public Uri Link(string path)
    {
        var url = new Uri(Base, path);
        if (url.Scheme != Base.Scheme || url.Authority != Base.Authority || url.UserInfo.Length != 0)
            throw new InvalidDataException("Invalid library link.");
        return url;
    }

    private async Task<T> Request<T>(string path, bool post = false, bool desktop = false, CancellationToken token = default)
    {
        using var request = new HttpRequestMessage(post ? HttpMethod.Post : HttpMethod.Get, Link(path));
        if (desktop)
        {
            if (Base.Host != "127.0.0.1") throw new InvalidOperationException("Share a local folder first.");
            request.Headers.Add("X-MovieStream-Desktop", "1");
        }
        using var response = await Http.SendAsync(request, token);
        if (!response.IsSuccessStatusCode)
        {
            var reason = (await response.Content.ReadAsStringAsync(token)).Trim();
            throw new IOException(reason.Length is > 0 and < 240 ? reason : $"Server returned {(int)response.StatusCode}.");
        }
        return await response.Content.ReadFromJsonAsync<T>(cancellationToken: token) ?? throw new InvalidDataException();
    }

    public Task<Movie[]> List(CancellationToken token = default) => Request<Movie[]>("/api/movies", token: token);
    public Task<Movie[]> Rescan() => Request<Movie[]>("/api/rescan", true, true);
    public Task<Movie> Get(string id) => Request<Movie>($"/api/movies/{Uri.EscapeDataString(id)}");
    public Task<Movie> Prepare(string id) => Request<Movie>($"/api/movies/{Uri.EscapeDataString(id)}/prepare", true);
    public Task<Storage> Storage(string? action = null) =>
        Request<Storage>("/api/storage" + (action == null ? "" : "?action=" + action), action != null, true);
    public Task<Match[]> Search(string title) =>
        Request<Match[]>("/api/matches?title=" + Uri.EscapeDataString(title), desktop: true);
    public Task<Movie> SetMatch(string id, int value) =>
        Request<Movie>($"/api/movies/{Uri.EscapeDataString(id)}/match?tmdb={value}", true, true);

    public async Task Clear(string id)
    {
        using var response = await Http.DeleteAsync(Link($"/api/movies/{Uri.EscapeDataString(id)}/progress"));
        response.EnsureSuccessStatusCode();
    }

    public async Task Save(Movie movie, double position, bool watched)
    {
        using var response = await Http.PutAsJsonAsync(Link($"/api/movies/{Uri.EscapeDataString(movie.Id)}/progress"),
            new { position, duration = movie.Duration, watched });
        response.EnsureSuccessStatusCode();
    }
}
