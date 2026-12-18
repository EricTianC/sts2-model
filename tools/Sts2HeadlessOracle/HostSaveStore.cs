// Adapted from YuuLuo/spirenet (MIT License, see LICENSE.upstream-spirenet).
using System.Text;
using MegaCrit.Sts2.Core.Saves;

namespace Sts2HeadlessOracle;

/// <summary>
/// Bounded in-memory ISaveStore replacing the game's MockGodotFileIo (which logs every call/payload unboundedly).
/// </summary>
internal sealed class HostSaveStore : ISaveStore
{
    private readonly Dictionary<string, string> _files = new(StringComparer.Ordinal);
    private readonly HashSet<string> _dirs = new(StringComparer.Ordinal);
    private readonly Dictionary<string, DateTimeOffset> _mtimes = new(StringComparer.Ordinal);

    private static string Norm(string path) => path.Replace('\\', '/').TrimEnd('/');

    public string? ReadFile(string path) => _files.TryGetValue(Norm(path), out string? v) ? v : null;
    public Task<string?> ReadFileAsync(string path) => Task.FromResult(ReadFile(path));

    public void WriteFile(string path, string content)
    {
        string p = Norm(path);
        _files[p] = content;
        _mtimes[p] = DateTimeOffset.UnixEpoch;
    }

    public void WriteFile(string path, byte[] content) => WriteFile(path, Encoding.UTF8.GetString(content));
    public Task WriteFileAsync(string path, string content) { WriteFile(path, content); return Task.CompletedTask; }
    public Task WriteFileAsync(string path, byte[] content) { WriteFile(path, content); return Task.CompletedTask; }
    public bool FileExists(string path) => _files.ContainsKey(Norm(path));
    public bool DirectoryExists(string path) => _dirs.Contains(Norm(path));

    public void DeleteFile(string path)
    {
        string p = Norm(path);
        _files.Remove(p);
        _mtimes.Remove(p);
    }

    public void RenameFile(string sourcePath, string destinationPath)
    {
        string s = Norm(sourcePath);
        if (_files.Remove(s, out string? v))
        {
            _mtimes.Remove(s);
            WriteFile(destinationPath, v);
        }
    }

    public string[] GetFilesInDirectory(string directoryPath)
    {
        string prefix = Norm(directoryPath) + "/";
        var r = new List<string>();
        foreach (string k in _files.Keys)
        {
            if (k.StartsWith(prefix, StringComparison.Ordinal) && k.IndexOf('/', prefix.Length) < 0)
                r.Add(k[prefix.Length..]);
        }
        r.Sort(StringComparer.Ordinal);
        return r.ToArray();
    }

    public string[] GetDirectoriesInDirectory(string directoryPath)
    {
        string prefix = Norm(directoryPath) + "/";
        var r = new List<string>();
        foreach (string k in _dirs)
        {
            if (k.StartsWith(prefix, StringComparison.Ordinal) && k.IndexOf('/', prefix.Length) < 0)
                r.Add(k[prefix.Length..]);
        }
        r.Sort(StringComparer.Ordinal);
        return r.ToArray();
    }

    public void CreateDirectory(string directoryPath) => _dirs.Add(Norm(directoryPath));
    public void DeleteDirectory(string directoryPath) => _dirs.Remove(Norm(directoryPath));
    public void DeleteTemporaryFiles(string directoryPath) { }
    public DateTimeOffset GetLastModifiedTime(string path) => _mtimes.TryGetValue(Norm(path), out DateTimeOffset t) ? t : DateTimeOffset.UnixEpoch;
    public int GetFileSize(string path) => _files.TryGetValue(Norm(path), out string? v) ? Encoding.UTF8.GetByteCount(v) : 0;
    public void SetLastModifiedTime(string path, DateTimeOffset time) => _mtimes[Norm(path)] = time;
    public string GetFullPath(string filename) => filename;
}
