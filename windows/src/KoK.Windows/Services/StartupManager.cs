using Microsoft.Win32;
using System.Reflection;

namespace KoK.Windows.Services;

/// <summary>Per-user startup entry. No admin rights or installer are required.</summary>
public static class StartupManager
{
    private const string RunKey = @"Software\Microsoft\Windows\CurrentVersion\Run";
    private const string ValueName = "KoK";

    public static string ExpectedCommand => $"\"{ExecutablePath}\" --background";

    private static string ExecutablePath
    {
        get
        {
            var processPath = Environment.ProcessPath;
            if (!string.IsNullOrWhiteSpace(processPath)
                && !Path.GetFileName(processPath).Equals("dotnet.exe", StringComparison.OrdinalIgnoreCase))
            {
                return processPath;
            }
            var entry = Assembly.GetEntryAssembly()?.Location;
            if (!string.IsNullOrWhiteSpace(entry))
            {
                var candidate = Path.ChangeExtension(entry, ".exe");
                if (File.Exists(candidate))
                {
                    return candidate;
                }
            }
            return processPath ?? Path.Combine(AppContext.BaseDirectory, "KoK.exe");
        }
    }

    public static bool IsEnabled()
    {
        try
        {
            using var key = Registry.CurrentUser.OpenSubKey(RunKey, writable: false);
            return string.Equals(key?.GetValue(ValueName) as string, ExpectedCommand, StringComparison.OrdinalIgnoreCase);
        }
        catch
        {
            return false;
        }
    }

    public static bool SetEnabled(bool enabled)
    {
        try
        {
            using var key = Registry.CurrentUser.OpenSubKey(RunKey, writable: true)
                ?? Registry.CurrentUser.CreateSubKey(RunKey);
            if (key is null)
            {
                return false;
            }
            if (enabled)
            {
                key.SetValue(ValueName, ExpectedCommand);
            }
            else
            {
                key.DeleteValue(ValueName, throwOnMissingValue: false);
            }
            return true;
        }
        catch
        {
            return false;
        }
    }
}
