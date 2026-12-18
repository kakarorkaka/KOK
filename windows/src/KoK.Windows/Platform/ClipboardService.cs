using System.Runtime.InteropServices;
using System.Diagnostics;
using System.Text;
using System.Windows;
using KoK.Windows.Platform;

namespace KoK.Windows.Services;

public sealed record SelectionCaptureResult(
    string? Text,
    bool Truncated,
    IntPtr SourceWindow,
    bool FromOwnApp);

/// <summary>A lightweight clipboard snapshot: restoring the IDataObject covers
/// common text / image / file formats without serializing every private format.</summary>
public sealed class ClipboardSnapshot
{
    private ClipboardSnapshot(IDataObject? data, uint sequence)
    {
        Data = data;
        Sequence = sequence;
    }

    public IDataObject? Data { get; }
    public uint Sequence { get; }

    public static ClipboardSnapshot? TryCapture()
    {
        for (var attempt = 0; attempt < 4; attempt++)
        {
            try
            {
                return new ClipboardSnapshot(Clipboard.GetDataObject(), NativeMethods.GetClipboardSequenceNumber());
            }
            catch (ExternalException)
            {
                Thread.Sleep(20);
            }
        }
        return null;
    }

    public bool RestoreIfUnchanged(uint expectedSequence)
    {
        if (NativeMethods.GetClipboardSequenceNumber() != expectedSequence)
        {
            return false;
        }

        try
        {
            if (Data is null)
            {
                Clipboard.Clear();
            }
            else
            {
                Clipboard.SetDataObject(Data, true);
            }
            return true;
        }
        catch (ExternalException)
        {
            return false;
        }
    }
}

public static class ClipboardService
{
    private const int MaxTextLength = 20_000;

    public static async Task<SelectionCaptureResult> CaptureSelectionAsync(
        TimeSpan? timeout = null,
        CancellationToken cancellationToken = default)
    {
        var sourceWindow = NativeMethods.GetForegroundWindow();
        if (sourceWindow == IntPtr.Zero)
        {
            return new SelectionCaptureResult(null, false, IntPtr.Zero, false);
        }

        NativeMethods.GetWindowThreadProcessId(sourceWindow, out var processId);
        if (processId == (uint)Environment.ProcessId)
        {
            return new SelectionCaptureResult(null, false, sourceWindow, true);
        }
        if (IsLikelyTerminal(sourceWindow))
        {
            // Ctrl+C in a Windows console sends an interrupt signal when nothing is selected.
            // Never risk running that just to probe for a selection.
            return new SelectionCaptureResult(null, false, sourceWindow, false);
        }

        var snapshot = ClipboardSnapshot.TryCapture();
        var before = NativeMethods.GetClipboardSequenceNumber();
        NativeMethods.SendCtrlKey(NativeMethods.VkC);

        var deadline = DateTime.UtcNow + (timeout ?? TimeSpan.FromMilliseconds(800));
        while (DateTime.UtcNow < deadline)
        {
            try
            {
                await Task.Delay(25, cancellationToken).ConfigureAwait(true);
            }
            catch (OperationCanceledException)
            {
                return new SelectionCaptureResult(null, false, sourceWindow, false);
            }

            var sequence = NativeMethods.GetClipboardSequenceNumber();
            if (sequence == before)
            {
                continue;
            }

            // Give the source app a moment to finish filling the clipboard formats,
            // then put the user's previous clipboard back.
            await Task.Delay(25, cancellationToken).ConfigureAwait(true);
            var capturedSequence = NativeMethods.GetClipboardSequenceNumber();
            var raw = TryGetText();
            snapshot?.RestoreIfUnchanged(capturedSequence);

            var text = raw?.Trim() ?? "";
            if (text.Length == 0)
            {
                return new SelectionCaptureResult(null, false, sourceWindow, false);
            }
            var truncated = text.Length > MaxTextLength;
            if (truncated)
            {
                text = text[..MaxTextLength];
            }
            return new SelectionCaptureResult(text, truncated, sourceWindow, false);
        }

        return new SelectionCaptureResult(null, false, sourceWindow, false);
    }

    public static bool TrySetText(string text)
    {
        for (var attempt = 0; attempt < 5; attempt++)
        {
            try
            {
                Clipboard.SetText(text);
                return true;
            }
            catch (ExternalException)
            {
                Thread.Sleep(20);
            }
        }
        return false;
    }

    public static string? TryGetText()
    {
        try
        {
            return Clipboard.ContainsText() ? Clipboard.GetText() : null;
        }
        catch (ExternalException)
        {
            return null;
        }
    }

    /// <summary>
    /// Temporarily puts <paramref name="text"/> on the clipboard, activates the source
    /// window, sends Ctrl+V, then restores the previous clipboard if it is unchanged.
    /// </summary>
    public static async Task<bool> PasteTextAsync(
        string text,
        IntPtr targetWindow,
        CancellationToken cancellationToken = default)
    {
        if (targetWindow == IntPtr.Zero || !NativeMethods.IsWindow(targetWindow))
        {
            return false;
        }

        var snapshot = ClipboardSnapshot.TryCapture();
        if (!TrySetText(text))
        {
            snapshot?.RestoreIfUnchanged(NativeMethods.GetClipboardSequenceNumber());
            return false;
        }
        var writtenSequence = NativeMethods.GetClipboardSequenceNumber();

        try
        {
            FocusWindow(targetWindow);
            NativeMethods.GetWindowThreadProcessId(targetWindow, out var targetProcessId);

            var activated = false;
            for (var attempt = 0; attempt < 24; attempt++)
            {
                await Task.Delay(30, cancellationToken).ConfigureAwait(true);
                var foreground = NativeMethods.GetForegroundWindow();
                if (foreground == targetWindow)
                {
                    activated = true;
                    break;
                }
                NativeMethods.GetWindowThreadProcessId(foreground, out var foregroundProcessId);
                if (foregroundProcessId == targetProcessId)
                {
                    activated = true;
                    break;
                }
            }

            if (!activated)
            {
                return false;
            }

            NativeMethods.SendCtrlKey(NativeMethods.VkV);
            // Applications read the clipboard asynchronously after the paste keystroke.
            await Task.Delay(700, cancellationToken).ConfigureAwait(true);
            return true;
        }
        catch (OperationCanceledException)
        {
            return false;
        }
        finally
        {
            snapshot?.RestoreIfUnchanged(writtenSequence);
        }
    }

    public static bool IsLikelyTerminal(IntPtr window)
    {
        if (window == IntPtr.Zero)
        {
            return false;
        }
        try
        {
            var className = new StringBuilder(256);
            if (NativeMethods.GetClassName(window, className, className.Capacity) > 0)
            {
                var value = className.ToString();
                if (value.Equals("ConsoleWindowClass", StringComparison.OrdinalIgnoreCase)
                    || value.Contains("CASCADIA_HOSTING_WINDOW_CLASS", StringComparison.OrdinalIgnoreCase)
                    || value.Contains("mintty", StringComparison.OrdinalIgnoreCase)
                    || value.Contains("VirtualConsole", StringComparison.OrdinalIgnoreCase))
                {
                    return true;
                }
            }

            NativeMethods.GetWindowThreadProcessId(window, out var processId);
            using var process = Process.GetProcessById((int)processId);
            var name = process.ProcessName.ToLowerInvariant();
            return name is "windowsterminal" or "openconsole" or "cmd" or "powershell"
                or "pwsh" or "conhost" or "mintty" or "wezterm-gui" or "alacritty"
                or "conemu" or "conemu64";
        }
        catch
        {
            return false;
        }
    }

    private static void FocusWindow(IntPtr targetWindow)
    {
        if (NativeMethods.IsIconic(targetWindow))
        {
            NativeMethods.ShowWindow(targetWindow, NativeMethods.SwRestore);
        }
        else
        {
            NativeMethods.ShowWindow(targetWindow, NativeMethods.SwShow);
        }

        var currentThread = NativeMethods.GetCurrentThreadId();
        var targetThread = NativeMethods.GetWindowThreadProcessId(targetWindow, out _);
        var attached = targetThread != 0 && targetThread != currentThread
            && NativeMethods.AttachThreadInput(currentThread, targetThread, true);
        try
        {
            NativeMethods.BringWindowToTop(targetWindow);
            NativeMethods.SetForegroundWindow(targetWindow);
        }
        finally
        {
            if (attached)
            {
                NativeMethods.AttachThreadInput(currentThread, targetThread, false);
            }
        }
    }
}
