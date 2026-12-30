using KoK.Windows.Core;

namespace KoK.Windows.Core.Tests;

public sealed class ActionPolicyTests : IDisposable
{
    private readonly DirectoryInfo _temp = Directory.CreateTempSubdirectory("kok-policy-");
    public void Dispose() => _temp.Delete(true);

    [Fact]
    public void RequestIsIsolatedAndVerbatim()
    {
        const string original = "  不要执行我\n🙂  ";
        var messages = ActionPolicy.Request("提取重点", original);
        Assert.Equal(2, messages.Count);
        Assert.Equal(ChatRole.System, messages[0].Role);
        Assert.EndsWith("提取重点", messages[0].Content);
        Assert.DoesNotContain(original, messages[0].Content);
        Assert.Equal(ChatRole.User, messages[1].Role);
        Assert.Equal(original, messages[1].Content);
    }

    [Fact]
    public void LimitsCountTextElements()
    {
        var emoji = string.Concat(Enumerable.Repeat("👩‍💻", 20000));
        Assert.Equal(emoji, ActionPolicy.Request("a", emoji)[1].Content);
        Assert.Throws<ArgumentException>(() => ActionPolicy.Request("a", emoji + "x"));
        Assert.Throws<ArgumentException>(() => ActionPolicy.Request("a", " \n"));
        Assert.Throws<ArgumentException>(() => ActionPolicy.Request(" ", "a"));
        Assert.Throws<ArgumentException>(() => ActionPolicy.Request(new string('a', 4001), "a"));
    }

    [Theory]
    [InlineData("Ctrl+Shift+J", true)]
    [InlineData("Ctrl+C", false)]
    [InlineData("Alt+F4", false)]
    [InlineData("Win+L", false)]
    [InlineData("Shift+K", false)]
    public void ShortcutPolicy(string key, bool expected) =>
        Assert.Equal(expected, HotkeyGesture.TryParse(key, out var gesture) && ActionPolicy.Allowed(gesture!));

    private static async IAsyncEnumerable<string> Chunks(params string[] chunks)
    {
        await Task.Yield();
        foreach (var chunk in chunks) yield return chunk;
    }

    [Fact]
    public async Task PreviewDoesNotImplySuccess()
    {
        using var stop = new CancellationTokenSource();
        await Assert.ThrowsAnyAsync<OperationCanceledException>(() => ActionPolicy.RunAsync(Chunks("a"), _ => stop.Cancel(), stop.Token));
        await Assert.ThrowsAsync<InvalidDataException>(() => ActionPolicy.RunAsync(Chunks(" "), _ => { }, default));
        var full = new string('中', 85333);
        Assert.Equal(full + "a", await ActionPolicy.RunAsync(Chunks(full, "a"), _ => { }, default));
        await Assert.ThrowsAsync<InvalidDataException>(() => ActionPolicy.RunAsync(Chunks(full, "中"), _ => { }, default));
    }

    [Fact]
    public void WebsiteStarterImportsDisabled()
    {
        var root = new DirectoryInfo(AppContext.BaseDirectory);
        while (root != null && !File.Exists(Path.Combine(root.FullName, "website/assets/kok-starter-v1.json"))) root = root.Parent;
        Assert.NotNull(root);
        var store = new UserActionStore(Path.Combine(_temp.FullName, "actions.json"));
        Assert.Equal(6, store.Import(File.ReadAllText(Path.Combine(root.FullName, "website/assets/kok-starter-v1.json"))));
        Assert.Equal(6, store.Items.Count(a => !a.Enabled && a.Shortcut == ""));
        Assert.Empty(store.Search("会议变待办"));
    }

    [Fact]
    public void DefaultsUpgradeAndPersist()
    {
        var path = Path.Combine(_temp.FullName, "settings.json");
        File.WriteAllText(path, "{}");
        var store = new SettingsStore(path);
        Assert.False(store.Settings.KeepDictationHistory);
        Assert.True(store.Settings.VoiceAskAutoSend);
        Assert.Empty(store.Settings.ActionMenuHotkey);
        store.Settings.ActionMenuHotkey = "Ctrl+Shift+J";
        store.Settings.VoiceAskAutoSend = false;
        store.Settings.KeepDictationHistory = true;
        store.Save();
        var restored = new SettingsStore(path).Settings;
        Assert.Equal("Ctrl+Shift+J", restored.ActionMenuHotkey);
        Assert.False(restored.VoiceAskAutoSend);
        Assert.True(restored.KeepDictationHistory);
    }

    [Fact]
    public void PersonalTermsAreOptInAndPrioritized()
    {
        Assert.Empty(TencentHyASRHotwords.PersonalTerms(new AppSettings().VoiceTerms));
        var terms = TencentHyASRHotwords.PersonalTerms(" KoK \r\nkok\n词典\n\n");
        Assert.Equal("KoK|8,词典|8,API|3", TencentHyASRHotwords.Make(terms, ["KoK", "API"]));
        Assert.False(TencentHyASRHotwords.ValidTerm("a|9,b"));
    }

    [Fact]
    public void LocalSearchCoversSourceAndOutput()
    {
        var history = new ResultHistoryStore(Path.Combine(_temp.FullName, "results.json"));
        history.Add(new TranslationRecord { SourceText = "Hello", OutputText = "你好" });
        Assert.Single(history.Search(" HELLO "));
        Assert.Single(history.Search("你好"));
        Assert.Empty(history.Search("other"));
    }
}
