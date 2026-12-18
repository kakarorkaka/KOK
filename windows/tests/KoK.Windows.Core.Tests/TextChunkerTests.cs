using KoK.Windows.Core;

namespace KoK.Windows.Core.Tests;

public class TextChunkerTests
{
    [Fact]
    public void EmptyText_ReturnsNoChunks()
    {
        Assert.Empty(TextChunker.Chunks("  \r\n "));
        Assert.Empty(TextChunker.Chunks(null));
    }

    [Fact]
    public void ShortLines_AreGroupedWithoutLosingLineBreaks()
    {
        var chunks = TextChunker.Chunks("one\ntwo\nthree", 20);

        Assert.Equal("one\ntwo\nthree", Assert.Single(chunks));
    }

    [Fact]
    public void LongPage_SplitsOnLineBoundariesWithinLimit()
    {
        var text = string.Join("\n", Enumerable.Range(0, 20).Select(i => $"line {i:D2} {new string('x', 20)}"));

        var chunks = TextChunker.Chunks(text, 100);

        Assert.True(chunks.Count > 1);
        Assert.All(chunks, chunk => Assert.True(chunk.Length <= 100));
        Assert.Equal(
            text.Replace(" ", "").Replace("\n", ""),
            string.Concat(chunks).Replace(" ", "").Replace("\n", ""));
    }

    [Fact]
    public void LineLongerThanLimit_IsHardSplit()
    {
        var chunks = TextChunker.Chunks(new string('a', 25), 10);

        Assert.Equal(new[] { "aaaaaaaaaa", "aaaaaaaaaa", "aaaaa" }, chunks);
    }
}
