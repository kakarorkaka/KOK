using KoK.Windows.Core;

namespace KoK.Windows.Core.Tests;

public sealed class SettingsStoreTests : IDisposable
{
    private readonly string _directory =
        Path.Combine(Path.GetTempPath(), "kok-win-tests-" + Guid.NewGuid().ToString("N"));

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

    private string SettingsPath => Path.Combine(_directory, "settings.json");

    [Fact]
    public void NewSettingsDoNotClaimAnyCaptureKey()
    {
        var store = new SettingsStore(SettingsPath);
        Assert.Empty(store.Settings.ScreenshotHotkey);
        Assert.Empty(new SettingsStore(SettingsPath).Settings.ScreenshotHotkey);
        Assert.True(HotkeyGesture.TryParseOptional("  ", out var key));
        Assert.Null(key);
        Assert.False(HotkeyGesture.TryParse("  ", out _));
        Assert.False(HotkeyGesture.TryParseOptional("Alt+Space+Q", out _));
    }

    [Theory]
    [InlineData("Alt+C")]
    [InlineData("Ctrl+Shift+F6")]
    public void UpgradingPreservesPriorCaptureBindingUntilExplicitlyCleared(string binding)
    {
        Directory.CreateDirectory(_directory);
        File.WriteAllText(SettingsPath, KoKJson.Serialize(new { screenshotHotkey = binding }));
        var store = new SettingsStore(SettingsPath);
        Assert.Equal(binding, store.Settings.ScreenshotHotkey);
        Assert.True(HotkeyGesture.TryParseOptional(binding, out var key));
        Assert.Equal(binding, key!.ToString());
        Assert.Equal(binding, new SettingsStore(SettingsPath).Settings.ScreenshotHotkey);
        store.Settings.ScreenshotHotkey = "";
        store.Save();
        Assert.Empty(new SettingsStore(SettingsPath).Settings.ScreenshotHotkey);
    }

    [Fact]
    public void NewStore_SeedsBuiltinProviderAndSelections()
    {
        var store = new SettingsStore(SettingsPath);

        var provider = Assert.Single(store.Settings.Providers, item => item.IsBuiltIn());
        Assert.Equal(KoKBuiltinService.ProviderId, provider.Id);
        Assert.Equal(KoKBuiltinService.Endpoint, provider.ApiUrl);
        Assert.Equal(store.Settings.InstallId, provider.ApiKey);
        Assert.Equal(KoKBuiltinService.ModelId, store.TranslationEngine?.Id);
        Assert.Equal(KoKBuiltinService.ModelId, store.ChatEngine?.Id);
        Assert.True(File.Exists(SettingsPath));
        Assert.True(Guid.TryParse(store.Settings.InstallId, out _));
    }

    [Fact]
    public void ProviderPromptsAndSelections_RoundTripThroughJson()
    {
        var store = new SettingsStore(SettingsPath);
        var provider = new Provider
        {
            Name = "Custom",
            Type = EngineType.OpenAICompatible,
            ApiUrl = "https://example.invalid/v1/chat/completions",
            ApiKey = "sk-test",
            Models =
            [
                new ProviderModel { Name = "Model A", ModelName = "model-a" }
            ]
        };
        store.AddProvider(provider);
        store.SelectTranslationEngine(provider.Models[0].Id);
        store.SelectChatEngine(provider.Models[0].Id);
        store.Settings.GlobalSystemPrompt = "translate {{TARGET_LANG}}";
        store.Settings.Direction = TranslateDirection.Ja;
        store.Save();

        var reloaded = new SettingsStore(SettingsPath);

        Assert.Equal(store.Settings.InstallId, reloaded.Settings.InstallId);
        Assert.Contains(reloaded.Settings.Providers, item => item.Name == "Custom" && item.ApiKey == "sk-test");
        Assert.Equal(provider.Models[0].Id, reloaded.Settings.SelectedEngineId);
        Assert.Equal(provider.Models[0].Id, reloaded.Settings.ChatEngineId);
        Assert.Equal("translate {{TARGET_LANG}}", reloaded.Settings.GlobalSystemPrompt);
        Assert.Equal(TranslateDirection.Ja, reloaded.Settings.Direction);
        Assert.Equal(KoKBuiltinService.ProviderId, reloaded.Settings.Providers[0].Id);
    }

    [Fact]
    public void ChatSelection_NeverResolvesToADeepLProvider()
    {
        var store = new SettingsStore(SettingsPath);
        var deepl = new Provider
        {
            Name = "DeepL",
            Type = EngineType.DeepL,
            ApiUrl = "https://api-free.deepl.com/v2/translate",
            ApiKey = "key",
            Models = [new ProviderModel { Name = "DeepL", ModelName = "default" }]
        };
        store.AddProvider(deepl);

        store.SelectChatEngine(deepl.Models[0].Id);

        Assert.NotEqual(deepl.Models[0].Id, store.Settings.ChatEngineId);
        Assert.NotNull(store.ChatEngine);
        Assert.True(store.ChatEngine!.Type.SupportsChat());
    }

    [Fact]
    public void CorruptSettingsFile_IsPreservedAndAppCanStart()
    {
        Directory.CreateDirectory(_directory);
        File.WriteAllText(SettingsPath, "{ this is not json");

        var store = new SettingsStore(SettingsPath);

        Assert.NotNull(store.TranslationEngine);
        Assert.Single(store.Settings.Providers, item => item.IsBuiltIn());
        Assert.NotEmpty(Directory.GetFiles(_directory, "settings.json.corrupt-*"));
    }

    [Fact]
    public void DeepLProvider_GetsOneSelectableDefaultModel()
    {
        var store = new SettingsStore(SettingsPath);
        var deepl = new Provider
        {
            Name = "DeepL",
            Type = EngineType.DeepL,
            ApiUrl = "https://api-free.deepl.com/v2/translate",
            ApiKey = "key"
        };

        store.AddProvider(deepl);

        var saved = Assert.Single(store.Settings.Providers, item => item.Name == "DeepL");
        Assert.Single(saved.Models);
        Assert.Contains(store.Engines, engine => engine.Type == EngineType.DeepL);
        Assert.DoesNotContain(store.ChatEngines, engine => engine.Type == EngineType.DeepL);
    }
}
