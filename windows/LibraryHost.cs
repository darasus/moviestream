using System.Diagnostics;
using Makaretu.Dns;

namespace MovieStream;

internal sealed class LibraryHost : IDisposable
{
    private Process? child;
    private readonly Queue<string> log = new();
    public bool Running => child is { HasExited: false } && Folder != null;
    public string? Folder { get; private set; }
    public string? Addresses { get; private set; }
    public string Log { get { lock (log) return string.Join(Environment.NewLine, log); } }
    private ServiceDiscovery? advertiser;

    public void Append(string text)
    {
        lock (log)
        {
            log.Enqueue(text);
            if (log.Count > 500) log.Dequeue();
        }
    }

    public async Task<Library> Start(string folder)
    {
        Dispose();
        var info = new ProcessStartInfo(Path.Combine(AppContext.BaseDirectory, "moviestream-server.exe"))
        {
            UseShellExecute = false, CreateNoWindow = true,
            RedirectStandardInput = true, RedirectStandardOutput = true, RedirectStandardError = true,
            ArgumentList = { "-stop-with-stdin", "-report-ready", "-advertise=false", folder }
        };
        foreach (var tool in new[] { "ffmpeg.exe", "ffprobe.exe" })
            if (!File.Exists(Path.Combine(AppContext.BaseDirectory, tool)))
                throw new IOException("MovieStream’s media tools are missing. Reinstall the app to share a library.");
        info.Environment["NoDefaultCurrentDirectoryInExePath"] = "1";
        info.Environment["PATH"] = AppContext.BaseDirectory + ";" + Environment.SystemDirectory;
        var metadataKey = ""; // release metadata key
        if (metadataKey.Length > 0 && !info.Environment.ContainsKey("TMDB_TOKEN"))
            info.Environment["TMDB_TOKEN"] = metadataKey;
        var process = Process.Start(info) ?? throw new IOException("Unable to start MovieStream.");
        child = process;
        process.ErrorDataReceived += (_, e) => { if (e.Data is string text) Append(text); };
        process.BeginErrorReadLine();
        var line = await process.StandardOutput.ReadLineAsync();
        if (process != child) throw new OperationCanceledException();
        if (line is null || process.HasExited)
            throw new IOException("Check that port 8765 is free. See the server log in Settings.");
        var words = line.Split(' ', StringSplitOptions.RemoveEmptyEntries);
        ushort port = ushort.Parse(words[0]);
        Folder = folder;
        Addresses = string.Join("    ", words.Skip(1).Select(ip => $"http://{ip}:{port}"));
        try
        {
            advertiser = new ServiceDiscovery();
            var service = new ServiceProfile(Environment.MachineName, "_moviestream._tcp", port);
            service.AddProperty("path", "/");
            advertiser.Advertise(service);
            advertiser.Announce(service);
        }
        catch (Exception e) { Append("Discovery unavailable. Connect by address. " + e.Message); }
        return new Library($"http://127.0.0.1:{port}");
    }

    public void Dispose()
    {
        if (advertiser != null)
        {
            try { advertiser.Unadvertise(); advertiser.Dispose(); }
            catch (Exception e) { Append(e.Message); }
            advertiser = null;
        }
        Folder = Addresses = null;
        if (child is null) return;
        using var process = child;
        child = null;
        if (process.HasExited) return;
        try { process.StandardInput.Close(); }
        catch (IOException e) { Append(e.Message); }
        if (!process.WaitForExit(3000)) process.Kill(entireProcessTree: true);
    }
}
