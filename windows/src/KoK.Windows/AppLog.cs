using System.Text;
using KoK.Windows.Core;

namespace KoK.Windows;

/// <summary>Small local log for diagnosing Windows integration issues. Never log selected text.</summary>
public static class AppLog
{
    private static readonly object Gate = new();

    public static void Info(string message) => Write("INFO", message, null);

    public static void Error(string message, Exception? exception = null) =>
        Write("ERROR", message, exception);

    private static void Write(string level, string message, Exception? exception)
    {
        try
        {
            lock (Gate)
            {
                Directory.CreateDirectory(KoKPaths.LogDirectory);
                var path = Path.Combine(KoKPaths.LogDirectory, "koke.log");
                var info = new FileInfo(path);
                if (info.Exists && info.Length > 1_000_000)
                {
                    var rotated = Path.Combine(KoKPaths.LogDirectory, "koke.previous.log");
                    File.Move(path, rotated, overwrite: true);
                }
                var builder = new StringBuilder();
                builder.Append(DateTimeOffset.Now.ToString("yyyy-MM-dd HH:mm:ss.fff zzz"))
                    .Append(' ').Append(level).Append(' ').Append(message);
                if (exception is not null)
                {
                    builder.AppendLine().Append(exception);
                }
                builder.AppendLine();
                File.AppendAllText(path, builder.ToString());
            }
        }
        catch
        {
            // Logging must never break the app.
        }
    }
}
