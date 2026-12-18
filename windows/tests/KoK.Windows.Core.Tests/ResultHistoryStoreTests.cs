using KoK.Windows.Core;

namespace KoK.Windows.Core.Tests;

public sealed class ResultHistoryStoreTests : IDisposable
{
    private readonly string _directory =
        Path.Combine(Path.GetTempPath(), "kok-win-history-tests-" + Guid.NewGuid().ToString("N"));

    public void Dispose()
    {
        try
        {
            Directory.Delete(_directory, recursive: true);
        }
        catch
        {
            // best effort
        }
    }

    [Fact]
    public void Add_KeepsNewestFirstAndCapsAtOneHundred()
    {
        var store = new ResultHistoryStore(Path.Combine(_directory, "results.json"));
        for (var index = 0; index < 105; index++)
        {
            store.Add(new TranslationRecord
            {
                SourceText = index.ToString(),
                OutputText = "out",
                EngineName = "test",
                Timestamp = DateTimeOffset.UnixEpoch.AddMinutes(index)
            });
        }

        var records = store.Records;

        Assert.Equal(ResultHistoryStore.MaxRecords, records.Count);
        Assert.Equal("104", records[0].SourceText);
        Assert.Equal("5", records[^1].SourceText);
    }

    [Fact]
    public void History_PersistsAndCanBeCleared()
    {
        var path = Path.Combine(_directory, "results.json");
        var store = new ResultHistoryStore(path);
        var record = store.Add(new TranslationRecord
        {
            SourceText = "hello",
            OutputText = "你好",
            EngineName = "test"
        });

        var reloaded = new ResultHistoryStore(path);
        Assert.Single(reloaded.Records);
        Assert.Equal(record.Id, reloaded.Records[0].Id);
        Assert.Equal("你好", reloaded.Records[0].OutputText);

        reloaded.Clear();
        Assert.Empty(new ResultHistoryStore(path).Records);
    }
}
