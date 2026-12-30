using System.Runtime.InteropServices;
using System.Text;
using System.Windows.Automation;

namespace KoK.Windows.Platform;

/// <summary>
/// Captures the foreground application's selected text through UI Automation's
/// TextPattern (never by simulating Ctrl+C) and supports replacing exactly that
/// selection in a native Win32 Edit control with EM_REPLACESEL. The clipboard and
/// keyboard are never touched. Anything that cannot be re-proven at write time is
/// refused.
/// </summary>
internal sealed class VerifiedSelection
{
    private const int MaxSelectionLength = 20_000;

    // The whole control text is compared to prove the selection still exists at the
    // same place. Larger documents are still readable, but are not replaced.
    private const int MaxControlTextLength = 1_000_000;

    private const uint SendTimeoutMs = 500;
    private const uint SmtoBlock = 0x0001;
    private const uint SmtoAbortIfHung = 0x0002;
    private const uint WmGetText = 0x000D;
    private const uint WmGetTextLength = 0x000E;
    private const uint EmReplaceSel = 0x00C2;
    private const uint EmGetSel = 0x00B0;
    private const uint EmGetLimitText = 0x00D5;
    private const int GwlStyle = -16;
    private const int WsDisabled = 0x08000000;
    private const int EsReadonly = 0x00000800;
    private const int EsPassword = 0x00000020;
    private const uint GaRoot = 2;
    private const int MaxTreeDepth = 64;

    private static readonly SemaphoreSlim ReplaceGate = new(1, 1);

    private readonly NativeEditTarget? _target;

    private VerifiedSelection(string text, NativeEditTarget? target)
    {
        Text = text;
        _target = target;
        CanReplace = target is not null;
    }

    /// <summary>The exact selected text reported by TextPattern, without trimming.</summary>
    public string Text { get; }

    /// <summary>True only when this capture is a native, editable Edit selection that can be re-verified.</summary>
    public bool CanReplace { get; }

    /// <summary>
    /// Reads the current non-empty selection of the focused control. Returns null
    /// when the target is KoK itself, a password field, not a single readable
    /// TextPattern selection, or longer than 20,000 characters.
    /// </summary>
    public static async Task<VerifiedSelection?> CaptureAsync()
    {
        var window = NativeMethods.GetForegroundWindow();
        if (window == IntPtr.Zero) return null;
        try
        {
            var result = await Task.Run(() => Capture(window)).WaitAsync(TimeSpan.FromSeconds(2));
            return NativeMethods.GetForegroundWindow() == window ? result : null;
        }
        catch (TimeoutException) { return null; }
    }

    private static VerifiedSelection? Capture(IntPtr window)
    {
        try
        {
            if (window != NativeMethods.GetForegroundWindow()) return null;
            if (window == IntPtr.Zero || !NativeMethods.IsWindow(window)) return null;
            if (NativeMethods.IsIconic(window)) return null;

            var windowThreadId = NativeMethods.GetWindowThreadProcessId(window, out var processId);
            if (windowThreadId == 0 || processId == 0 || processId == (uint)Environment.ProcessId) return null;

            var focused = AutomationElement.FocusedElement;
            if (focused is null || !IsUsableFocus(focused, window)) return null;
            var focusedProcessId = focused.Current.ProcessId;
            var focusRuntimeId = focused.GetRuntimeId();
            if (!TryReadSingleSelection(focused, out var textPattern, out var text)) return null;
            if (text is null || textPattern is null) return null;

            // The UIA reads can take a while; make sure they all describe the same moment
            // and the same foreground window before keeping the snapshot.
            if (NativeMethods.GetForegroundWindow() != window) return null;
            var focusedAgain = AutomationElement.FocusedElement;
            if (focusedAgain is null || focusedAgain.Current.ProcessId != focusedProcessId) return null;
            if (!RuntimeIdEquals(focusedAgain.GetRuntimeId(), focusRuntimeId)) return null;

            NativeEditTarget? target = null;
            if (focusRuntimeId is { Length: > 0 })
            {
                target = TryCaptureTarget(focused, textPattern, text, window, windowThreadId, processId, focusRuntimeId);
            }

            return new VerifiedSelection(text, target);
        }
        catch (Exception ex) when (ex is not OutOfMemoryException)
        {
            return null;
        }
    }

    /// <summary>
    /// Replaces the captured selection with <paramref name="result"/> only if this
    /// instance is replaceable, <paramref name="expectedSource"/> is exactly the
    /// captured text, and the same window, focus control, selection and control text
    /// can still be proven. Never uses the clipboard or simulated paste.
    /// </summary>
    public async Task<bool> ReplaceAsync(string expectedSource, string result)
    {
        var target = _target;
        if (target is null || !CanReplace) return false;
        if (expectedSource is null || result is null) return false;
        if (!string.Equals(expectedSource, Text, StringComparison.Ordinal)) return false;

        // A NUL would truncate the native Edit text and could leave a different result
        // than the one that gets verified afterwards.
        if (string.IsNullOrWhiteSpace(result) || result.IndexOf('\0') >= 0) return false;

        await ReplaceGate.WaitAsync().ConfigureAwait(false);
        try
        {
            // Re-focus only the original process, and only on an explicit write-back click.
            var foreground = NativeMethods.GetForegroundWindow();
            if (foreground != target.Window)
            {
                NativeMethods.GetWindowThreadProcessId(foreground, out var owner);
                if (owner != (uint)Environment.ProcessId ||
                    NativeMethods.GetWindowThreadProcessId(target.Window, out var pid) != target.WindowThreadId ||
                    pid != target.ProcessId || !NativeMethods.SetForegroundWindow(target.Window)) return false;
                await Task.Delay(80).ConfigureAwait(false);
            }
            return await Task.Run(() => ReplaceCore(target, result)).ConfigureAwait(false);
        }
        catch (Exception ex) when (ex is not OutOfMemoryException)
        {
            return false;
        }
        finally
        {
            ReplaceGate.Release();
        }
    }

    private static NativeEditTarget? TryCaptureTarget(
        AutomationElement focused,
        TextPattern textPattern,
        string selectionText,
        IntPtr window,
        uint windowThreadId,
        uint processId,
        int[] focusRuntimeId)
    {
        try
        {
            if (textPattern.DocumentRange.GetAttributeValue(TextPattern.IsReadOnlyAttribute) is not false) return null;
            if (!focused.Current.IsEnabled || focused.Current.IsOffscreen) return null;
            if (selectionText.IndexOf('\0') >= 0) return null;

            var controlHandle = new IntPtr(focused.Current.NativeWindowHandle);
            if (!IsNativeEdit(controlHandle, window, processId)) return null;
            if (!TryGetThreadFocus(windowThreadId, window, controlHandle)) return null;
            if (!TryReadControlText(controlHandle, out var fullText)) return null;
            if (CountOccurrences(fullText, selectionText, out var selectionStart) != 1) return null;
            if (selectionStart < 0 || selectionStart + selectionText.Length > fullText.Length) return null;

            var target = new NativeEditTarget(
                window,
                windowThreadId,
                processId,
                focusRuntimeId,
                controlHandle,
                fullText,
                selectionText,
                selectionStart);

            return TryReadLive(target, out _) ? target : null;
        }
        catch (Exception ex) when (ex is not OutOfMemoryException)
        {
            return null;
        }
    }

    private static bool ReplaceCore(NativeEditTarget target, string result)
    {
        try
        {
            if (!TryPrepareExpected(target, result, out var expected) || expected.Length > MaxControlTextLength) return false;
            if (SendMessageTimeout(target.ControlHandle, EmGetLimitText, IntPtr.Zero, IntPtr.Zero,
                    SmtoAbortIfHung | SmtoBlock, SendTimeoutMs, out var limit) == IntPtr.Zero || expected.Length > limit.ToInt64()) return false;
            if ((GetWindowLong(target.ControlHandle, GwlStyle) & 4) == 0 && (result.Contains('\r') || result.Contains('\n'))) return false;

            // Re-prove the target, selection and content immediately before the write.
            // EM_REPLACESEL then acts on the Edit control's own current selection without
            // touching the clipboard or synthesising any input.
            if (!TryPrepareExpected(target, result, out expected)) return false;
            // EM_GETSEL with null pointers packs two 16-bit offsets. Reject overflow.
            if (SendMessageTimeout(target.ControlHandle, EmGetSel, IntPtr.Zero, IntPtr.Zero,
                    SmtoAbortIfHung | SmtoBlock, SendTimeoutMs, out var range) == IntPtr.Zero ||
                (range.ToInt64() & 0xffff) != target.SelectionStart ||
                ((range.ToInt64() >> 16) & 0xffff) != target.SelectionStart + target.SelectionText.Length ||
                NativeMethods.GetForegroundWindow() != target.Window ||
                !TryGetThreadFocus(target.WindowThreadId, target.Window, target.ControlHandle)) return false;

            if (SendMessageTimeout(
                target.ControlHandle,
                EmReplaceSel,
                new IntPtr(1),
                result,
                SmtoAbortIfHung | SmtoBlock,
                SendTimeoutMs,
                out _) == IntPtr.Zero) return false;

            // EM_REPLACESEL has no documented result value; prove the outcome by reading
            // the control's entire text back. If this cannot be proven, report failure.
            if (!NativeMethods.IsWindow(target.ControlHandle)) return false;
            var threadId = NativeMethods.GetWindowThreadProcessId(target.ControlHandle, out var processId);
            if (threadId == 0 || processId != target.ProcessId) return false;
            if (!TryReadControlText(target.ControlHandle, out var after)) return false;
            return ContentEquals(after, expected);
        }
        catch (Exception ex) when (ex is not OutOfMemoryException)
        {
            return false;
        }
    }

    private static bool TryPrepareExpected(NativeEditTarget target, string result, out string expected)
    {
        expected = string.Empty;
        if (!TryReadLive(target, out var fullText)) return false;
        if (CountOccurrences(fullText, target.SelectionText, out var index) != 1) return false;
        if (index != target.SelectionStart) return false;
        if (index < 0 || index + target.SelectionText.Length > fullText.Length) return false;

        expected = fullText.Substring(0, index)
                   + result
                   + fullText.Substring(index + target.SelectionText.Length);
        return true;
    }

    /// <summary>
    /// Proves that the target window, focused control, selection and entire control
    /// text are still exactly the values captured earlier.
    /// </summary>
    private static bool TryReadLive(NativeEditTarget target, out string fullText)
    {
        fullText = string.Empty;
        try
        {
            if (target.Window == IntPtr.Zero || !NativeMethods.IsWindow(target.Window)) return false;
            if (NativeMethods.IsIconic(target.Window) || !IsWindowVisible(target.Window)) return false;
            if (NativeMethods.GetForegroundWindow() != target.Window) return false;

            var windowThreadId = NativeMethods.GetWindowThreadProcessId(target.Window, out var processId);
            if (windowThreadId == 0 || windowThreadId != target.WindowThreadId || processId != target.ProcessId) return false;
            if (processId == 0 || processId == (uint)Environment.ProcessId) return false;

            var focused = AutomationElement.FocusedElement;
            if (focused is null) return false;
            if (focused.Current.ProcessId != (int)target.ProcessId) return false;
            if (!RuntimeIdEquals(focused.GetRuntimeId(), target.FocusRuntimeId)) return false;
            if (new IntPtr(focused.Current.NativeWindowHandle) != target.ControlHandle) return false;
            if (!focused.Current.IsEnabled || focused.Current.IsOffscreen) return false;
            if (!IsInWindow(focused, target.Window)) return false;
            if (HasPassword(focused)) return false;

            if (!IsNativeEdit(target.ControlHandle, target.Window, target.ProcessId)) return false;
            if (!TryGetThreadFocus(target.WindowThreadId, target.Window, target.ControlHandle)) return false;

            if (!focused.TryGetCurrentPattern(TextPattern.Pattern, out var patternObject)
                || patternObject is not TextPattern textPattern)
            {
                return false;
            }
            if (textPattern.DocumentRange.GetAttributeValue(TextPattern.IsReadOnlyAttribute) is not false) return false;

            var ranges = textPattern.GetSelection();
            if (ranges is null || ranges.Length != 1) return false;
            if (ranges[0] is null) return false;
            var selectedText = ranges[0].GetText(MaxSelectionLength + 1);
            if (!string.Equals(selectedText, target.SelectionText, StringComparison.Ordinal)) return false;

            if (!TryReadControlText(target.ControlHandle, out fullText)) return false;
            if (!string.Equals(fullText, target.FullText, StringComparison.Ordinal)) return false;

            // Close the snapshot with the same foreground window and focus it started with.
            if (NativeMethods.GetForegroundWindow() != target.Window) return false;
            var focusedAgain = AutomationElement.FocusedElement;
            if (focusedAgain is null || focusedAgain.Current.ProcessId != (int)target.ProcessId) return false;
            if (!RuntimeIdEquals(focusedAgain.GetRuntimeId(), target.FocusRuntimeId)) return false;

            return true;
        }
        catch (Exception ex) when (ex is not OutOfMemoryException)
        {
            fullText = string.Empty;
            return false;
        }
    }

    private static bool IsUsableFocus(AutomationElement focused, IntPtr window)
    {
        var focusedProcessId = focused.Current.ProcessId;
        if (focusedProcessId <= 0 || focusedProcessId == Environment.ProcessId) return false;
        if (!IsInWindow(focused, window)) return false;
        // Rejects password fields and wrappers around them (UIA IsPassword).
        return !HasPassword(focused);
    }

    private static bool TryReadSingleSelection(AutomationElement element, out TextPattern? textPattern, out string? text)
    {
        textPattern = null;
        text = null;

        if (!element.TryGetCurrentPattern(TextPattern.Pattern, out var patternObject)
            || patternObject is not TextPattern pattern)
        {
            return false;
        }

        var first = pattern.GetSelection();
        if (first is null || first.Length != 1 || first[0] is null) return false;
        var firstText = first[0].GetText(MaxSelectionLength + 1);
        if (string.IsNullOrWhiteSpace(firstText) || firstText.Length > MaxSelectionLength) return false;

        // The selection must not change while the range is being read.
        var second = pattern.GetSelection();
        if (second is null || second.Length != 1 || second[0] is null) return false;
        if (!string.Equals(first[0].GetText(MaxSelectionLength + 1), firstText, StringComparison.Ordinal)) return false;
        if (!string.Equals(second[0].GetText(MaxSelectionLength + 1), firstText, StringComparison.Ordinal)) return false;

        textPattern = pattern;
        text = firstText;
        return true;
    }

    private static bool IsInWindow(AutomationElement element, IntPtr window)
    {
        var current = element;
        for (var depth = 0; depth < MaxTreeDepth && current is not null; depth++)
        {
            if (new IntPtr(current.Current.NativeWindowHandle) == window) return true;
            current = TreeWalker.RawViewWalker.GetParent(current);
        }
        return false;
    }

    private static bool HasPassword(AutomationElement element)
    {
        var current = element;
        for (var depth = 0; depth < MaxTreeDepth && current is not null; depth++)
        {
            if (current.Current.IsPassword) return true;
            current = TreeWalker.RawViewWalker.GetParent(current);
        }
        return false;
    }

    private static bool IsNativeEdit(IntPtr handle, IntPtr window, uint processId)
    {
        if (handle == IntPtr.Zero || handle == window || !NativeMethods.IsWindow(handle)) return false;
        if (!IsWindowVisible(handle)) return false;
        var threadId = NativeMethods.GetWindowThreadProcessId(handle, out var handleProcessId);
        if (threadId == 0 || handleProcessId != processId) return false;
        if (processId == 0 || processId == (uint)Environment.ProcessId) return false;
        if (GetAncestor(handle, GaRoot) != window) return false;

        var className = new StringBuilder(64);
        if (NativeMethods.GetClassName(handle, className, className.Capacity) <= 0) return false;
        // Only the system Edit class is accepted. Its messages, including EM_REPLACESEL,
        // have the documented edit-control semantics; RichEdit, WinUI/XAML text boxes,
        // custom "EDIT"-named window classes and browsers are refused.
        if (!string.Equals(className.ToString(), "Edit", StringComparison.Ordinal)) return false;

        var style = GetWindowLong(handle, GwlStyle);
        if (style == 0 && Marshal.GetLastWin32Error() != 0) return false;
        if ((style & (WsDisabled | EsReadonly | EsPassword)) != 0) return false;
        return true;
    }

    private static bool TryGetThreadFocus(uint threadId, IntPtr window, IntPtr controlHandle)
    {
        if (threadId == 0) return false;
        var info = new GUITHREADINFO { cbSize = (uint)Marshal.SizeOf<GUITHREADINFO>() };
        if (!GetGUIThreadInfo(threadId, ref info)) return false;
        return info.hwndActive == window && info.hwndFocus == controlHandle;
    }

    /// <summary>Reads the entire native Edit text; any truncation or timeout fails.</summary>
    private static bool TryReadControlText(IntPtr handle, out string text)
    {
        text = string.Empty;

        if (SendMessageTimeout(
                handle,
                WmGetTextLength,
                IntPtr.Zero,
                IntPtr.Zero,
                SmtoAbortIfHung | SmtoBlock,
                SendTimeoutMs,
                out var lengthResult) == IntPtr.Zero)
        {
            return false;
        }

        var length = lengthResult.ToInt64();
        if (length < 0 || length > MaxControlTextLength) return false;

        // Two extra characters detect a text change between the length query and the read:
        // the copied count would then differ from the queried length.
        var buffer = new StringBuilder((int)length + 2);
        if (SendMessageTimeout(
                handle,
                WmGetText,
                new IntPtr((int)length + 2),
                buffer,
                SmtoAbortIfHung | SmtoBlock,
                SendTimeoutMs,
                out _) == IntPtr.Zero)
        {
            return false;
        }
        if (buffer.Length != (int)length) return false;

        text = buffer.ToString();
        return true;
    }

    private static int CountOccurrences(string haystack, string needle, out int index)
    {
        index = -1;
        if (needle.Length == 0 || haystack.Length < needle.Length) return 0;

        var count = 0;
        var position = 0;
        while (position <= haystack.Length - needle.Length)
        {
            var found = haystack.IndexOf(needle, position, StringComparison.Ordinal);
            if (found < 0) break;
            if (count == 0) index = found;
            count++;
            if (count > 1) break;
            position = found + 1;
        }
        return count;
    }

    private static bool ContentEquals(string actual, string expected)
    {
        if (string.Equals(actual, expected, StringComparison.Ordinal)) return true;
        // A native multiline Edit may canonicalise line endings while storing the result.
        // Accept only that representation difference, never a missing or extra character.
        return string.Equals(NormalizeNewlines(actual), NormalizeNewlines(expected), StringComparison.Ordinal);
    }

    private static string NormalizeNewlines(string value) =>
        value.Replace("\r\n", "\n", StringComparison.Ordinal).Replace('\r', '\n');

    private static bool RuntimeIdEquals(int[]? left, int[]? right)
    {
        if (left is null || right is null || left.Length == 0 || left.Length != right.Length) return false;
        for (var i = 0; i < left.Length; i++)
        {
            if (left[i] != right[i]) return false;
        }
        return true;
    }

    private sealed class NativeEditTarget
    {
        public NativeEditTarget(
            IntPtr window,
            uint windowThreadId,
            uint processId,
            int[] focusRuntimeId,
            IntPtr controlHandle,
            string fullText,
            string selectionText,
            int selectionStart)
        {
            Window = window;
            WindowThreadId = windowThreadId;
            ProcessId = processId;
            FocusRuntimeId = (int[])focusRuntimeId.Clone();
            ControlHandle = controlHandle;
            FullText = fullText;
            SelectionText = selectionText;
            SelectionStart = selectionStart;
        }

        public IntPtr Window { get; }
        public uint WindowThreadId { get; }
        public uint ProcessId { get; }
        public int[] FocusRuntimeId { get; }
        public IntPtr ControlHandle { get; }
        public string FullText { get; }
        public string SelectionText { get; }
        public int SelectionStart { get; }
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct GUITHREADINFO
    {
        public uint cbSize;
        public uint flags;
        public IntPtr hwndActive;
        public IntPtr hwndFocus;
        public IntPtr hwndCapture;
        public IntPtr hwndMenuOwner;
        public IntPtr hwndMoveSize;
        public IntPtr hwndCaret;
        public RECT rcCaret;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct RECT
    {
        public int left;
        public int top;
        public int right;
        public int bottom;
    }

    [DllImport("user32.dll", EntryPoint = "SendMessageTimeoutW", CharSet = CharSet.Unicode, ExactSpelling = true, SetLastError = true)]
    private static extern IntPtr SendMessageTimeout(IntPtr hWnd, uint msg, IntPtr wParam, IntPtr lParam, uint flags, uint timeout, out IntPtr result);

    [DllImport("user32.dll", EntryPoint = "SendMessageTimeoutW", CharSet = CharSet.Unicode, ExactSpelling = true, SetLastError = true)]
    private static extern IntPtr SendMessageTimeout(IntPtr hWnd, uint msg, IntPtr wParam, StringBuilder lParam, uint flags, uint timeout, out IntPtr result);

    [DllImport("user32.dll", EntryPoint = "SendMessageTimeoutW", CharSet = CharSet.Unicode, ExactSpelling = true, SetLastError = true)]
    private static extern IntPtr SendMessageTimeout(IntPtr hWnd, uint msg, IntPtr wParam, string lParam, uint flags, uint timeout, out IntPtr result);

    [DllImport("user32.dll", EntryPoint = "GetWindowLongW", ExactSpelling = true, SetLastError = true)]
    private static extern int GetWindowLong(IntPtr hWnd, int nIndex);

    [DllImport("user32.dll", EntryPoint = "GetAncestor", ExactSpelling = true)]
    private static extern IntPtr GetAncestor(IntPtr hWnd, uint gaFlags);

    [DllImport("user32.dll", EntryPoint = "IsWindowVisible", ExactSpelling = true)]
    private static extern bool IsWindowVisible(IntPtr hWnd);

    [DllImport("user32.dll", EntryPoint = "GetGUIThreadInfo", ExactSpelling = true, SetLastError = true)]
    private static extern bool GetGUIThreadInfo(uint idThread, ref GUITHREADINFO gui);
}
