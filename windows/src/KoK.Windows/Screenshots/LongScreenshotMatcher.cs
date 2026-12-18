using System.Runtime.InteropServices;
using Drawing = System.Drawing;
using Drawing2D = System.Drawing.Drawing2D;
using Imaging = System.Drawing.Imaging;

namespace KoK.Windows.Screenshots;

/// <summary>
/// Finds how many pixels content moved up between two frames. It matches a
/// downscaled signature first, then refines the estimate at native resolution.
/// </summary>
public static class LongScreenshotMatcher
{
    public static int FindVerticalShift(Drawing.Bitmap previous, Drawing.Bitmap current)
    {
        if (previous.Size != current.Size || current.Width < 8 || current.Height < 32)
        {
            return 0;
        }

        var previousGray = Grayscale(previous, out var width, out var height);
        var currentGray = Grayscale(current, out var currentWidth, out var currentHeight);
        if (width != currentWidth || height != currentHeight || height < 32)
        {
            return 0;
        }
        if (StandardDeviation(previousGray) < 1.5)
        {
            return 0;
        }

        var maxShift = Math.Min(height - 20, (int)(height * 0.85));
        if (maxShift < 1)
        {
            return 0;
        }

        var xSamples = Enumerable.Range(0, Math.Min(24, width))
            .Select(i => (int)((i + 0.5) * width / Math.Min(24, width)))
            .Distinct()
            .ToArray();

        // Prefer "no scroll" when the frames match at the same position. This
        // matters for pages with repeated rows, where a zero-cost periodic
        // shift could otherwise look like real scrolling.
        double zeroTotal = 0;
        var zeroCount = 0;
        var zeroRows = Math.Min(32, height);
        for (var row = 0; row < zeroRows; row++)
        {
            var y = (int)((row + 0.5) * height / zeroRows);
            var offset = y * width;
            foreach (var x in xSamples)
            {
                zeroTotal += Math.Abs(previousGray[offset + x] - currentGray[offset + x]);
                zeroCount++;
            }
        }
        var zeroScore = zeroTotal / Math.Max(1, zeroCount);

        var candidates = new List<(int Shift, double Score)>();
        for (var shift = 1; shift <= maxShift; shift++)
        {
            var overlap = height - shift;
            var rowSamples = Math.Min(32, overlap);
            double total = 0;
            var count = 0;
            for (var row = 0; row < rowSamples; row++)
            {
                var y = (int)((row + 0.5) * overlap / rowSamples);
                var previousRow = (y + shift) * width;
                var currentRow = y * width;
                foreach (var x in xSamples)
                {
                    total += Math.Abs(previousGray[previousRow + x] - currentGray[currentRow + x]);
                    count++;
                }
            }
            var score = total / Math.Max(1, count);
            candidates.Add((shift, score));
        }
        if (candidates.Count == 0)
        {
            return 0;
        }
        if (zeroScore <= candidates.Min(candidate => candidate.Score) + 0.75)
        {
            return 0;
        }

        var verticalScale = height / (double)current.Height;
        var seen = new HashSet<int>();
        var refinedCandidates = candidates
            .OrderBy(candidate => candidate.Score)
            .Select(candidate => (int)Math.Round(candidate.Shift / verticalScale))
            .Where(shift => seen.Add(shift))
            .Take(3)
            .ToList();
        var bestShift = 0;
        var bestFullScore = double.MaxValue;
        foreach (var approximate in refinedCandidates)
        {
            var (shift, score) = Refine(previous, current, approximate);
            if (shift > 0 && score < bestFullScore)
            {
                bestShift = shift;
                bestFullScore = score;
            }
        }
        return bestShift > 0 && bestFullScore <= 12 ? bestShift : 0;
    }

    private static (int Shift, double Score) Refine(
        Drawing.Bitmap previous,
        Drawing.Bitmap current,
        int approximate)
    {
        var height = current.Height;
        var width = current.Width;
        var start = Math.Max(1, approximate - 4);
        var end = Math.Min(height - 1, approximate + 4);
        if (start > end)
        {
            return (0, double.MaxValue);
        }

        var xSamples = Enumerable.Range(0, Math.Min(24, width))
            .Select(i => (int)((i + 0.5) * width / Math.Min(24, width)))
            .Distinct()
            .ToArray();
        var bestShift = 0;
        var bestScore = double.MaxValue;
        for (var shift = start; shift <= end; shift++)
        {
            var overlap = height - shift;
            var rows = Math.Min(36, overlap);
            double total = 0;
            var count = 0;
            for (var row = 0; row < rows; row++)
            {
                var y = (int)((row + 0.5) * overlap / rows);
                foreach (var x in xSamples)
                {
                    var a = previous.GetPixel(x, y + shift);
                    var b = current.GetPixel(x, y);
                    total += Math.Abs(a.R - b.R) + Math.Abs(a.G - b.G) + Math.Abs(a.B - b.B);
                    count += 3;
                }
            }
            var score = total / Math.Max(1, count);
            if (score < bestScore)
            {
                bestScore = score;
                bestShift = shift;
            }
        }
        return (bestShift, bestScore);
    }

    private static byte[] Grayscale(Drawing.Bitmap source, out int width, out int height)
    {
        var scale = Math.Min(1.0, 600.0 / source.Height);
        if (source.Width * scale > 1600)
        {
            scale = 1600.0 / source.Width;
        }
        width = Math.Max(8, (int)Math.Round(source.Width * scale));
        height = Math.Max(8, (int)Math.Round(source.Height * scale));
        using var small = new Drawing.Bitmap(width, height, Imaging.PixelFormat.Format24bppRgb);
        using (var graphics = Drawing.Graphics.FromImage(small))
        {
            graphics.InterpolationMode = Drawing2D.InterpolationMode.HighQualityBilinear;
            graphics.PixelOffsetMode = Drawing2D.PixelOffsetMode.Half;
            graphics.DrawImage(source, new Drawing.Rectangle(0, 0, width, height));
        }

        var data = small.LockBits(
            new Drawing.Rectangle(0, 0, width, height),
            Imaging.ImageLockMode.ReadOnly,
            Imaging.PixelFormat.Format24bppRgb);
        try
        {
            var stride = data.Stride;
            var buffer = new byte[stride * height];
            Marshal.Copy(data.Scan0, buffer, 0, buffer.Length);
            var gray = new byte[width * height];
            for (var y = 0; y < height; y++)
            {
                var row = y * stride;
                for (var x = 0; x < width; x++)
                {
                    var index = row + x * 3;
                    gray[y * width + x] = (byte)((buffer[index] * 114
                        + buffer[index + 1] * 587
                        + buffer[index + 2] * 299) / 1000);
                }
            }
            return gray;
        }
        finally
        {
            small.UnlockBits(data);
        }
    }

    private static double StandardDeviation(byte[] samples)
    {
        double sum = 0;
        double sumOfSquares = 0;
        var stride = Math.Max(1, samples.Length / 4000);
        var count = 0;
        for (var index = 0; index < samples.Length; index += stride)
        {
            var value = samples[index];
            sum += value;
            sumOfSquares += value * value;
            count++;
        }
        if (count == 0)
        {
            return 0;
        }
        var mean = sum / count;
        return Math.Sqrt(Math.Max(0, sumOfSquares / count - mean * mean));
    }
}
