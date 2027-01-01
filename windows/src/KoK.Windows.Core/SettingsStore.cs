using System.Text.Json;
using System.Security.Cryptography;
using System.Text;

namespace KoK.Windows.Core;

/// <summary>
/// JSON-backed settings and provider store. The Windows app owns this file;
/// macOS keeps its own UserDefaults-backed store.
/// </summary>
public sealed class SettingsStore
{
    private readonly object _gate = new();

    public string FilePath { get; }
    public AppSettings Settings { get; private set; } = AppSettings.CreateDefault();

    public SettingsStore(string filePath)
    {
        FilePath = Path.GetFullPath(filePath);
        Load();
    }

    // Encrypt the complete document, including credentials added in future versions.
    // Reading a legacy JSON document migrates it atomically on the next Save.
    private const string ProtectedField = "protectedSettingsV1";

    private static string Encode(AppSettings settings)
    {
        var json = KoKJson.Serialize(settings);
        if (!OperatingSystem.IsWindows()) return json; // Portable core tests.
        var input = Encoding.UTF8.GetBytes(json);
        try
        {
            var encrypted = ProtectedData.Protect(input, null, DataProtectionScope.CurrentUser);
            return JsonSerializer.Serialize(new Dictionary<string, byte[]> { [ProtectedField] = encrypted });
        }
        finally { CryptographicOperations.ZeroMemory(input); }
    }

    private static AppSettings? Decode(string json)
    {
        using var doc = JsonDocument.Parse(json);
        if (!doc.RootElement.TryGetProperty(ProtectedField, out var field))
            return KoKJson.Deserialize<AppSettings>(json);
        if (!OperatingSystem.IsWindows())
            throw new PlatformNotSupportedException("请在原 Windows 用户账户下打开此配置。");
        var bytes = ProtectedData.Unprotect(field.GetBytesFromBase64(), null, DataProtectionScope.CurrentUser);
        try { return KoKJson.Deserialize<AppSettings>(Encoding.UTF8.GetString(bytes)); }
        finally { CryptographicOperations.ZeroMemory(bytes); }
    }

    public void Load()
    {
        lock (_gate)
        {
            var directory = Path.GetDirectoryName(FilePath);
            if (!string.IsNullOrEmpty(directory))
            {
                Directory.CreateDirectory(directory);
            }

            AppSettings? loaded = null;
            if (File.Exists(FilePath))
            {
                try
                {
                    var json = File.ReadAllText(FilePath);
                    loaded = Decode(json);
                }
                catch (Exception error) when (error is JsonException or InvalidOperationException or FormatException)
                {
                    // Never destroy a damaged settings file: move it aside and start fresh.
                    var backup = $"{FilePath}.corrupt-{DateTimeOffset.Now:yyyyMMddHHmmss}";
                    File.Move(FilePath, backup, overwrite: false);
                }
            }

            Settings = loaded ?? AppSettings.CreateDefault();
            Normalize();
            Save();
        }
    }

    public void Save()
    {
        lock (_gate)
        {
            Normalize();
            var directory = Path.GetDirectoryName(FilePath);
            if (!string.IsNullOrEmpty(directory))
            {
                Directory.CreateDirectory(directory);
            }

            var temp = FilePath + ".tmp";
            File.WriteAllText(temp, Encode(Settings));
            File.Move(temp, FilePath, overwrite: true);
        }
    }

    /// <summary>Re-establish invariants after external changes (add/delete provider etc.).</summary>
    public void Normalize()
    {
        if (string.IsNullOrWhiteSpace(Settings.InstallId) || !Guid.TryParse(Settings.InstallId, out _))
        {
            Settings.InstallId = Guid.NewGuid().ToString();
        }

        // The built-in provider is always present and first.
        var builtin = KoKBuiltinService.MakeProvider(Settings.InstallId);
        Settings.Providers.RemoveAll(provider => provider.IsBuiltIn());
        Settings.Providers.Insert(0, builtin);

        foreach (var provider in Settings.Providers)
        {
            provider.Models ??= [];
            provider.Note ??= "";
            provider.Website ??= "";
            if (provider.Type == EngineType.DeepL && provider.Models.Count == 0)
            {
                // DeepL is configured per provider rather than per model. One
                // synthetic model makes it selectable in the shared engine list.
                provider.Models.Add(new ProviderModel
                {
                    Name = "DeepL",
                    ModelName = "deepl",
                    IsEnabled = true
                });
            }
            if (string.IsNullOrWhiteSpace(provider.Name))
            {
                provider.Name = "未命名服务商";
            }
            foreach (var model in provider.Models)
            {
                if (string.IsNullOrWhiteSpace(model.ModelName))
                {
                    model.ModelName = model.Name;
                }
                if (string.IsNullOrWhiteSpace(model.Name))
                {
                    model.Name = model.ModelName;
                }
            }
        }

        EnsureSelections();
    }

    public void EnsureSelections()
    {
        var engines = Engines;
        if (Settings.SelectedEngineId is not Guid selectedId
            || engines.All(engine => engine.Id != selectedId))
        {
            Settings.SelectedEngineId = engines.FirstOrDefault()?.Id;
        }

        var chatEngines = ChatEngines;
        if (Settings.ChatEngineId is not Guid chatId
            || chatEngines.All(engine => engine.Id != chatId))
        {
            Settings.ChatEngineId = chatEngines.FirstOrDefault()?.Id ?? engines.FirstOrDefault()?.Id;
        }
    }

    public IReadOnlyList<EngineConfig> Engines => EngineConfigFactory.FlattenAll(Settings);

    public IReadOnlyList<EngineConfig> ChatEngines =>
        Engines.Where(engine => engine.Type.SupportsChat()).ToList();

    public EngineConfig? TranslationEngine =>
        Engines.FirstOrDefault(engine => engine.Id == Settings.SelectedEngineId);

    public EngineConfig? ChatEngine =>
        ChatEngines.FirstOrDefault(engine => engine.Id == Settings.ChatEngineId)
        ?? ChatEngines.FirstOrDefault();

    /// <summary>Flattened engines grouped by provider, for grouped selectors.</summary>
    public IReadOnlyList<(string ProviderName, IReadOnlyList<EngineConfig> Engines)> EngineGroups(bool chatOnly)
    {
        var result = new List<(string, IReadOnlyList<EngineConfig>)>();
        foreach (var provider in Settings.Providers.Where(provider => provider.IsEnabled))
        {
            var list = provider.Models
                .Where(model => model.IsEnabled && (!chatOnly || provider.Type.SupportsChat()))
                .Select(model => EngineConfigFactory.Flatten(provider, model))
                .ToList();
            if (list.Count > 0)
            {
                result.Add((provider.Name, list));
            }
        }
        return result;
    }

    public Provider? ProviderContaining(Guid modelId) =>
        Settings.Providers.FirstOrDefault(provider => provider.Models.Any(model => model.Id == modelId));

    public Provider AddProvider(Provider provider)
    {
        lock (_gate)
        {
            provider.Id = provider.Id == Guid.Empty ? Guid.NewGuid() : provider.Id;
            Settings.Providers.Add(provider);
            Normalize();
            Save();
            return provider;
        }
    }

    public void UpdateProvider(Provider provider)
    {
        lock (_gate)
        {
            if (provider.IsBuiltIn())
            {
                return;
            }
            var index = Settings.Providers.FindIndex(item => item.Id == provider.Id);
            if (index < 0)
            {
                return;
            }
            Settings.Providers[index] = provider;
            Normalize();
            Save();
        }
    }

    public void DeleteProvider(Guid providerId)
    {
        lock (_gate)
        {
            Settings.Providers.RemoveAll(provider => provider.Id == providerId && !provider.IsBuiltIn());
            Normalize();
            Save();
        }
    }

    public void SelectTranslationEngine(Guid id)
    {
        Settings.SelectedEngineId = id;
        Save();
    }

    public void SelectChatEngine(Guid id)
    {
        Settings.ChatEngineId = id;
        Save();
    }

    public void SetDirection(TranslateDirection direction)
    {
        Settings.Direction = direction;
        Save();
    }
}
