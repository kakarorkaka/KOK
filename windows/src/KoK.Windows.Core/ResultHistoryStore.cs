namespace KoK.Windows.Core;

/// <summary>Local translation history, newest first, capped at 100 entries.</summary>
public sealed class ResultHistoryStore
{
    public const int MaxRecords = 100;
    private readonly object _gate = new();
    private readonly List<TranslationRecord> _records = [];

    public string FilePath { get; }

    public event Action? Changed;

    public ResultHistoryStore(string filePath)
    {
        FilePath = Path.GetFullPath(filePath);
        Load();
    }

    public IReadOnlyList<TranslationRecord> Records
    {
        get
        {
            lock (_gate)
            {
                return _records.ToList();
            }
        }
    }

    public IReadOnlyList<TranslationRecord> Search(string query)
    {
        query = query.Trim();
        if (query.Length == 0) return Records;
        return Records.Where(r => r.SourceText?.Contains(query, StringComparison.OrdinalIgnoreCase) == true ||
            r.OutputText?.Contains(query, StringComparison.OrdinalIgnoreCase) == true).ToList();
    }

    private void Load()
    {
        lock (_gate)
        {
            if (!File.Exists(FilePath))
            {
                return;
            }
            try
            {
                var json = File.ReadAllText(FilePath);
                var loaded = KoKJson.Deserialize<List<TranslationRecord>>(json);
                if (loaded is not null)
                {
                    _records.Clear();
                    _records.AddRange(loaded.OrderByDescending(record => record.Timestamp).Take(MaxRecords));
                }
            }
            catch (Exception)
            {
                // A corrupted history must not prevent translation or startup.
                var backup = $"{FilePath}.corrupt-{DateTimeOffset.Now:yyyyMMddHHmmss}";
                try
                {
                    File.Move(FilePath, backup, overwrite: false);
                }
                catch
                {
                    // ignore
                }
            }
        }
    }

    private void SaveLocked()
    {
        var directory = Path.GetDirectoryName(FilePath);
        if (!string.IsNullOrEmpty(directory))
        {
            Directory.CreateDirectory(directory);
        }
        var temp = FilePath + ".tmp";
        File.WriteAllText(temp, KoKJson.Serialize(_records));
        File.Move(temp, FilePath, overwrite: true);
    }

    public TranslationRecord Add(TranslationRecord record)
    {
        lock (_gate)
        {
            _records.Insert(0, record);
            if (_records.Count > MaxRecords)
            {
                _records.RemoveRange(MaxRecords, _records.Count - MaxRecords);
            }
            SaveLocked();
        }
        Changed?.Invoke();
        return record;
    }

    public void Delete(Guid id)
    {
        lock (_gate)
        {
            _records.RemoveAll(record => record.Id == id);
            SaveLocked();
        }
        Changed?.Invoke();
    }

    public void Clear()
    {
        lock (_gate)
        {
            _records.Clear();
            SaveLocked();
        }
        Changed?.Invoke();
    }
}
