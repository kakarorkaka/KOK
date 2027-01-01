using System.Buffers.Binary;

namespace KoK.Windows.Core;

/// Windows issues a new sequence for each copy. Equality, not a timestamp or
/// numeric comparison, survives counter wrap and never requires a clipboard poll.
public sealed class CopiedImagePolicy(uint startupSequence)
{
    public enum Decision { Ignore, Inspect, Changed }
    public enum Source { None, Bitmap, Png, Sensitive, Files, Unsupported }

    private uint _seen = startupSequence;

    public Decision Decide(uint trigger, uint current, bool enabled)
    {
        if (!enabled) return Decision.Ignore;
        if (trigger == 0 || current != trigger) return Decision.Changed;
        return trigger == _seen ? Decision.Ignore : Decision.Inspect;
    }

    // Called only when a thumbnail is about to be presented. Esc, a lost
    // microphone and an interrupted gesture must not spend the next copy.
    public bool TryPresent(uint trigger, uint current, bool enabled)
    {
        if (Decide(trigger, current, enabled) != Decision.Inspect) return false;
        _seen = trigger;
        return true;
    }

    public void Remember(uint sequence) => _seen = sequence;

    public void Restore(uint prior, uint next)
    {
        // Voice insertion temporarily borrows the clipboard. A restored copy
        // keeps its original eligibility, whether already consumed or pending.
        if (prior == _seen) _seen = next;
    }

    // Header checks before WIC allocation. Reject APNG and dimensions that
    // exceed the same pixel budget as the image encoder.
    public static bool IsSinglePng(Stream stream)
    {
        Span<byte> header = stackalloc byte[8];
        if (stream.Length < 45 || stream.Length > 32 * 1024 * 1024) return false;
        stream.ReadExactly(header);
        if (!header.SequenceEqual(new byte[] { 137, 80, 78, 71, 13, 10, 26, 10 })) return false;
        bool dimensions = false;
        for (var i = 0; i < 4096 && stream.Length - stream.Position >= 12; i++)
        {
            stream.ReadExactly(header);
            var count = BinaryPrimitives.ReadUInt32BigEndian(header);
            if (count > stream.Length - stream.Position - 4) return false;
            var chunk = header[4..];
            if (i == 0)
            {
                if (count != 13 || !chunk.SequenceEqual("IHDR"u8)) return false;
                stream.ReadExactly(header);
                var width = BinaryPrimitives.ReadUInt32BigEndian(header);
                var height = BinaryPrimitives.ReadUInt32BigEndian(header[4..]);
                if (width == 0 || height == 0 || (ulong)width * height > 64_000_000) return false;
                dimensions = true;
                stream.Position += count - 8 + 4;
                continue;
            }
            if (chunk.SequenceEqual("acTL"u8) || chunk.SequenceEqual("IHDR"u8)) return false;
            if (chunk.SequenceEqual("IDAT"u8)) return dimensions;
            stream.Position += count + 4;
        }
        return false;
    }

    public static Source Classify(IEnumerable<string> formats)
    {
        var names = formats.ToHashSet(StringComparer.OrdinalIgnoreCase);
        if (names.Overlaps(["ExcludeClipboardContentFromMonitorProcessing", "CanIncludeInClipboardHistory",
            "CanUploadToCloudClipboard", "Clipboard Viewer Ignore", "application/x-kde-passwordManagerHint"]))
            return Source.Sensitive;
        // File lists can expose a thumbnail of just the first item. Never guess
        // which image was meant, and do not resolve paths or shell objects.
        if (names.Overlaps(["FileDrop", "FileGroupDescriptor", "FileGroupDescriptorW", "FileContents",
            "Shell IDList Array", "FileName", "FileNameW"])) return Source.Files;
        if (names.Contains("PNG") || names.Contains("image/png")) return Source.Png;
        if (names.Overlaps(["Bitmap", "DeviceIndependentBitmap", "Format17", "DIBV5"])) return Source.Bitmap;
        if (names.Any(n => n.StartsWith("image/", StringComparison.OrdinalIgnoreCase))) return Source.Unsupported;
        return Source.None;
    }
}
