using MovieStream;
using System.Text.Json;

void Check(bool ok, string description)
{
    if (!ok) throw new Exception(description);
}

void Reject(Action action)
{
    try { action(); }
    catch (IOException) { return; }
    throw new Exception("Invalid file operation succeeded");
}

var api = new Library("192.168.1.5");
Check(api.Base.AbsoluteUri == "http://192.168.1.5:8765/", "Default server port");
Check(api.Link("/stream/abc").AbsolutePath == "/stream/abc", "Stream path");
try { api.Link("file:///C:/Users"); throw new Exception("Local path accepted"); }
catch (InvalidDataException) { }
try { await api.Storage(); throw new Exception("Remote administration allowed"); }
catch (InvalidOperationException) { }

var movie = JsonSerializer.Deserialize<Movie>("""
  {"id":"123","title":"Rain","year":2024,"status":"ready","duration":6600,"position":2160,
   "file":"night/footage.mp4","genres":["Drama"],"watched":true,"rating":8.2,
   "episode":{"seriesID":"s","series":"Weather","season":2,"number":3,"label":"S02E03 · Rain","count":4,"first":false}}
  """, JsonSerializerOptions.Web)!;
Check(movie.Remaining == "1 h 14 min left" && movie.Details.Contains("Drama"), "Metadata and time remaining");
Check(!movie.Matches("weather", "All") && movie.Matches("Rain", "All"), "Show grouping and episode search");
Check(movie.Matches("FOOTAGE", "In Progress") && movie.Matches("drama", "All"), "File and genre search");
Check(!movie.Matches("", "Watched") && !movie.Matches("", "Unwatched"), "Progress filter excludes both other states");
Check((movie with { Position = 0 }).Matches("", "Watched"), "Watched filter");
Check((movie with { Position = 0, Watched = false }).Matches("", "Unwatched"), "Unwatched filter");
Check((movie with { Status = "queued", QueuePosition = 3 }).Preparation.Contains('3'), "Queue position");
Check((movie with { Status = "preparing", RemainingSeconds = 120 }).Preparation.Contains("2 min"), "Preparation estimate");

var temp = Directory.CreateTempSubdirectory("MovieStream");
try
{
    var files = new LibraryFiles(temp.FullName);
    string Local(string name) => Path.Combine(temp.FullName, name);
    foreach (var name in new[] { "Rain.mkv", "Rain.en.srt", "Rain.jpg", "Rain.Part2.mp4", "Rain.Part2.srt", "Other.jpg" })
        File.WriteAllText(Local(name), name);

    var group = files.Group("Rain.mkv");
    Check(group.Length == 3 && group.All(e => !e.Path.Contains("Part2")), "Companion selection");
    Reject(() => files.Resolve("../Rain.mkv"));
    Reject(() => files.Resolve(Local("Rain.mkv")));
    Reject(() => files.Resolve("Rain.jpg"));
    Reject(() => files.Rename("Rain.mkv", group, "../Outside"));
    Reject(() => files.Rename("Rain.mkv", group, "CON"));
    Reject(() => files.Rename("Rain.mkv", group, "Other"));
    Check(File.Exists(Local("Rain.mkv")) && !File.Exists(Local("Other.mkv")), "No partial rename on collision");
    File.AppendAllText(Local("Rain.jpg"), "changed");
    Reject(() => files.Verify("Rain.mkv", group));
    files.Rename("Rain.mkv", files.Group("Rain.mkv"), "Storm");
    Check(files.Group("Storm.mkv").Length == 3 && File.Exists(Local("Rain.Part2.srt")), "Sidecars moved together");
    files.Rename("Storm.mkv", files.Group("Storm.mkv"), "storm");
    Check(File.Exists(Local("storm.en.srt")), "Case-only rename");
    if (!OperatingSystem.IsWindows())
    {
        File.CreateSymbolicLink(Local("Link.mp4"), Local("storm.mkv"));
        Reject(() => files.Resolve("Link.mp4"));
    }
}
finally { temp.Delete(true); }
Console.WriteLine("MovieStream library and file checks passed.");
