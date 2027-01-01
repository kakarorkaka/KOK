using System.Buffers.Binary;
using KoK.Windows.Core;
using static KoK.Windows.Core.CopiedImagePolicy;

namespace KoK.Windows.Core.Tests;

public class CopiedImagePolicyTests
{
    [Fact]
    public void IgnorePreLaunchDataAndOnlySpendAChangedImageWhenPresented()
    {
        var copies = new CopiedImagePolicy(11);
        Assert.Equal(Decision.Ignore, copies.Decide(11, 11, true));
        Assert.Equal(Decision.Inspect, copies.Decide(12, 12, true));
        // Escape before delivery leaves the same copy available.
        Assert.Equal(Decision.Inspect, copies.Decide(12, 12, true));
        Assert.True(copies.TryPresent(12, 12, true));
        Assert.False(copies.TryPresent(12, 12, true));
        Assert.Equal(Decision.Ignore, copies.Decide(12, 12, true));
        Assert.True(copies.TryPresent(13, 13, true));
    }

    [Theory]
    [InlineData(0, 0)]
    [InlineData(11, 12)]
    [InlineData(11, 0)]
    [InlineData(11, 10)]
    public void AChangeDuringGestureOrRecognitionNeverPresents(uint trigger, uint delivery)
    {
        var copies = new CopiedImagePolicy(10);
        Assert.Equal(Decision.Changed, copies.Decide(trigger, delivery, true));
        Assert.False(copies.TryPresent(trigger, delivery, true));
        Assert.Equal(Decision.Inspect, copies.Decide(12, 12, true));
    }

    [Fact]
    public void RestorePreservesEligibilityOfAnImageDuringVoiceInsertion()
    {
        var copies = new CopiedImagePolicy(11);
        copies.Restore(11, 14);
        Assert.Equal(Decision.Ignore, copies.Decide(14, 14, true));
        copies.Restore(15, 18);
        Assert.Equal(Decision.Inspect, copies.Decide(18, 18, true));
    }

    [Fact]
    public void DisablingThenEnablingDoesNotResurrectCopies()
    {
        var copies = new CopiedImagePolicy(11);
        Assert.Equal(Decision.Ignore, copies.Decide(12, 12, false));
        Assert.False(copies.TryPresent(12, 12, false));
        copies.Remember(12);
        Assert.Equal(Decision.Ignore, copies.Decide(12, 12, true));
        Assert.True(copies.TryPresent(13, 13, true));
    }

    [Fact]
    public void HandlesSequenceCounterWraparound()
    {
        var copies = new CopiedImagePolicy(uint.MaxValue);
        Assert.True(copies.TryPresent(1, 1, true));
    }

    [Theory]
    [InlineData("ExcludeClipboardContentFromMonitorProcessing")]
    [InlineData("CanIncludeInClipboardHistory")]
    [InlineData("CanUploadToCloudClipboard")]
    [InlineData("Clipboard Viewer Ignore")]
    public void PrivacyFlagsWinOverRenderedPixels(string privacyFlag)
        => Assert.Equal(Source.Sensitive, Classify(["Bitmap", "PNG", privacyFlag]));

    [Theory]
    [InlineData("FileDrop")]
    [InlineData("FileGroupDescriptorW")]
    [InlineData("FileContents")]
    [InlineData("Shell IDList Array")]
    public void NeverChooseAThumbnailFromAFileList(string fileFormat)
        => Assert.Equal(Source.Files, Classify(["Bitmap", "image/png", fileFormat]));

    [Fact]
    public void AClipboardHasOneLogicalImageEvenWithSeveralPixelRepresentations()
    {
        Assert.Equal(Source.Png, Classify(["PNG", "Bitmap", "DeviceIndependentBitmap"]));
        Assert.Equal(Source.Bitmap, Classify(["DeviceIndependentBitmap"]));
        Assert.Equal(Source.Bitmap, Classify(["Bitmap", "UnicodeText"]));
        Assert.Equal(Source.Png, Classify(["image/png"]));
        Assert.Equal(Source.Unsupported, Classify(["image/gif"]));
        Assert.Equal(Source.None, Classify(["UnicodeText", "HTML Format"]));
    }

    [Fact]
    public void PngHeaderRejectsAnimatedOversizedAndTruncatedImagesBeforeDecode()
    {
        var png = Convert.FromBase64String("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+/a9sAAAAASUVORK5CYII=");
        Assert.True(IsSinglePng(new MemoryStream(png)));
        Assert.False(IsSinglePng(new MemoryStream(png[..40])));
        var animated = png.ToArray();
        "acTL"u8.CopyTo(animated.AsSpan(37, 4));
        Assert.False(IsSinglePng(new MemoryStream(animated)));
        BinaryPrimitives.WriteUInt32BigEndian(png.AsSpan(16, 4), 65536);
        BinaryPrimitives.WriteUInt32BigEndian(png.AsSpan(20, 4), 65536);
        Assert.False(IsSinglePng(new MemoryStream(png)));
    }
}
