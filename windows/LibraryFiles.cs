using System.Text.RegularExpressions;

namespace MovieStream;

// Used only for files reported by the child process that owns this folder.
internal sealed class LibraryFiles(string root)
{
    private static readonly HashSet<string> Videos = new(StringComparer.OrdinalIgnoreCase)
        { ".mp4", ".m4v", ".mov", ".mkv", ".avi", ".webm", ".ts", ".m2ts", ".mts", ".wmv", ".flv", ".mpg", ".mpeg" };
    private static readonly HashSet<string> Sidecars = new(StringComparer.OrdinalIgnoreCase)
        { ".srt", ".vtt", ".ass", ".ssa", ".sub", ".idx", ".jpg", ".jpeg", ".png", ".webp", ".nfo" };

    public string Resolve(string relative)
    {
        if (Path.IsPathRooted(relative) || !Videos.Contains(Path.GetExtension(relative)))
            throw new IOException("Invalid movie path.");
        var path = Path.GetFullPath(root);
        foreach (var part in relative.Split('/', '\\'))
        {
            if (part.Length == 0 || part.EndsWith('.') || part.EndsWith(' ') ||
                part.IndexOfAny(Path.GetInvalidFileNameChars()) >= 0)
                throw new IOException("Invalid movie path.");
            path = Path.Combine(path, part);
            if (File.GetAttributes(path).HasFlag(FileAttributes.ReparsePoint))
                throw new IOException("Linked files and folders cannot be modified.");
        }
        if (!File.Exists(path)) throw new IOException("Movie no longer exists.");
        return path;
    }

    public record Entry(string Path, long Size, DateTime Modified);
    public Entry[] Group(string relative)
    {
        var video = Resolve(relative);
        var prefix = Path.GetFileNameWithoutExtension(video) + ".";
        var entries = new DirectoryInfo(Path.GetDirectoryName(video)!).EnumerateFiles()
            .Where(f => f.Name.StartsWith(prefix, StringComparison.OrdinalIgnoreCase)).ToArray();
        var nested = entries.Where(f => Videos.Contains(f.Extension) &&
                Path.GetFileNameWithoutExtension(f.Name).Length >= prefix.Length)
            .Select(f => Path.GetFileNameWithoutExtension(f.Name) + ".").ToArray();
        var companions = entries.Where(f => Sidecars.Contains(f.Extension) &&
            !f.Attributes.HasFlag(FileAttributes.ReparsePoint) &&
            !nested.Any(p => f.Name.StartsWith(p, StringComparison.OrdinalIgnoreCase)));
        return companions.OrderBy(f => f.Name, StringComparer.Ordinal).Prepend(new FileInfo(video))
            .Select(f => new Entry(f.FullName, f.Length, f.LastWriteTimeUtc)).ToArray();
    }

    public void Verify(string relative, Entry[] confirmed)
    {
        if (!Group(relative).SequenceEqual(confirmed))
            throw new IOException("The files changed. Check the list again.");
    }

    public void Rename(string relative, Entry[] confirmed, string name)
    {
        Verify(relative, confirmed);
        name = name.Trim();
        if (name.Length == 0 || name.StartsWith('.') || name.EndsWith('.') ||
            name.IndexOfAny(Path.GetInvalidFileNameChars()) >= 0 ||
            Regex.IsMatch(name, @"^(CON|NUL|PRN|AUX|COM[1-9]|LPT[1-9])(\.|$)", RegexOptions.IgnoreCase))
            throw new IOException("Choose a valid Windows file name without the extension.");
        string stem = Path.GetFileNameWithoutExtension(confirmed[0].Path);
        if (stem == name) return;
        var folder = Path.GetDirectoryName(confirmed[0].Path)!;
        var moves = confirmed.Select(file =>
        {
            string target = Path.Combine(folder, name + Path.GetFileName(file.Path)[stem.Length..]);
            if ((File.Exists(target) || Directory.Exists(target)) &&
                !target.Equals(file.Path, StringComparison.OrdinalIgnoreCase))
                throw new IOException($"Already exists: {Path.GetFileName(target)}");
            return (file.Path, Temporary: Path.Combine(folder, ".moviestream-" + Guid.NewGuid()), Target: target);
        }).ToArray();

        // Stage in the original directory so case-only moves and rollback work on NTFS.
        var undo = new Stack<(string From, string To)>();
        void Move(string from, string to)
        {
            File.Move(from, to);
            undo.Push((to, from));
        }
        try
        {
            foreach (var move in moves) Move(move.Path, move.Temporary);
            foreach (var move in moves) Move(move.Temporary, move.Target);
        }
        catch (Exception failed)
        {
            var errors = new List<Exception> { failed };
            foreach (var move in undo)
            {
                try { File.Move(move.From, move.To); }
                catch (Exception error) { errors.Add(error); }
            }
            if (errors.Count > 1) throw new AggregateException("Check the original directory for partially moved files.", errors);
            throw;
        }
    }
}
