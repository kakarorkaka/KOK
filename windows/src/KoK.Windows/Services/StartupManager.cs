using Microsoft.Win32;

namespace KoK.Windows.Services;

/// <summary>Per-user startup entry. No admin rights or installer are required.</summary>
public static class StartupManager
{
    private const string RunKey = @"Software\Microsoft\Windows\CurrentVersion\Run";
    private const string ValueName = "KoK";

    public static string ExpectedCommand =>
        $"\"{Environment.ProcessPath ?? Path.Combine(AppContext.BaseDirectory, "KoK.exe")}\" --background";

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
