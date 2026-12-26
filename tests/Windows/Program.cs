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
Check(movie.Runtime.Contains("2024") && movie.Runtime.EndsWith("1 h 50 min"), "Compact runtime");
Check((movie with { Duration = 3600, Position = 0 }).Runtime.EndsWith("1 h"), "No empty minute component");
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

// Only run mutations against a fresh server launched here with temporary media and data.
if (args.Length == 2 && args[0] == "--server")
{
    var sandbox = Directory.CreateTempSubdirectory("MovieStreamServer");
    try
    {
        var folder = sandbox.CreateSubdirectory("movies").FullName;
        const string clip = "Rain (2026).mp4";
        var generate = new System.Diagnostics.ProcessStartInfo("ffmpeg")
        {
            ArgumentList = { "-loglevel", "error", "-f", "lavfi", "-i", "color=c=blue:s=320x180:r=10",
                "-t", "65", "-c:v", "libx264", "-pix_fmt", "yuv420p", Path.Combine(folder, clip) }
        };
        using (var encoder = System.Diagnostics.Process.Start(generate)!)
        {
            await encoder.WaitForExitAsync();
            Check(encoder.ExitCode == 0, "Generate test movie");
        }
        var start = new System.Diagnostics.ProcessStartInfo(Path.GetFullPath(args[1]))
        {
            UseShellExecute = false, RedirectStandardInput = true, RedirectStandardOutput = true,
            ArgumentList = { "-loopback", "-port", "0", "-report-ready", "-stop-with-stdin",
                "-cache", sandbox.CreateSubdirectory("cache").FullName, "-data", sandbox.CreateSubdirectory("data").FullName, folder }
        };
        start.Environment.Remove("TMDB_TOKEN");
        using var child = System.Diagnostics.Process.Start(start)!;
        try
        {
            var ready = await child.StandardOutput.ReadLineAsync().WaitAsync(TimeSpan.FromSeconds(30));
            var local = new Library("127.0.0.1:" + ready!.Split(' ')[0]);
            var original = (await local.List()).Single();
            Check(original.File == clip && original.Status == "ready", "Load playable movie");
            Check((await local.Storage("on-demand")).Automatic == false, "On-demand storage");
            Check((await local.Storage("automatic")).Automatic, "Automatic storage");
            await local.Save(original, 21, false);
            var files = new LibraryFiles(folder);
            files.Rename(clip, files.Group(clip), "Renamed");
            var renamed = (await local.Rescan()).Single();
            Check(renamed.Id == original.Id && renamed.Position == 21, "History follows rename");
            await local.Save(renamed, 0, true);
            Check((await local.Get(renamed.Id)).Watched, "Mark watched");
            await local.Clear(renamed.Id);
            Check(!(await local.Get(renamed.Id)).Watched, "Clear history");
            Check(!(await local.Storage("clear")).Automatic && File.Exists(Path.Combine(folder, "Renamed.mp4")),
                "Clearing copies keeps originals");
        }
        finally
        {
            child.StandardInput.Close();
            if (!child.WaitForExit(5000)) child.Kill(true);
        }
        Console.WriteLine("C# client and Go host integration passed.");
    }
    finally { sandbox.Delete(true); }
}
