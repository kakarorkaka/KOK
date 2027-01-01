using System.Windows;
using System.Windows.Controls;
using KoK.Windows.Core;

namespace KoK.Windows.Views;

public partial class ProviderEditorWindow : Window
{
    private readonly Provider? _original;
    private bool _loading;

    public Provider? Result { get; private set; }

    public ProviderEditorWindow(Provider? existing = null)
    {
        InitializeComponent();
        _original = existing;
        _loading = true;
        try
        {
            TypeBox.ItemsSource = UiChoices.EngineTypes;
            TypeBox.SelectedItem = UiChoices.EngineTypes
                .First(choice => choice.Value == (existing?.Type ?? EngineType.OpenAICompatible));
            if (existing is null)
            {
                HeadingText.Text = "添加服务商";
                PresetBox.ItemsSource = ProviderPresets.All;
                NameBox.Text = "";
                UrlBox.Text = "";
                KeyBox.Password = "";
                ModelsBox.Text = "";
                NoteBox.Text = "";
            }
            else
            {
                HeadingText.Text = "编辑服务商";
                PresetPanel.Visibility = Visibility.Collapsed;
                NameBox.Text = existing.Name;
                UrlBox.Text = existing.ApiUrl;
                KeyBox.Password = existing.ApiKey;
                NoteBox.Text = existing.Note;
                ModelsBox.Text = string.Join("\n",
                    existing.Models.Select(model =>
                        model.Name == model.ModelName
                            ? model.ModelName
                            : $"{model.ModelName} | {model.Name}"));
            }
        }
        finally
        {
            _loading = false;
        }
    }

    private void PresetBox_SelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (_loading || PresetBox.SelectedItem is not ProviderTemplate template)
        {
            return;
        }
        NameBox.Text = template.Name;
        TypeBox.SelectedItem = UiChoices.EngineTypes.First(choice => choice.Value == template.Type);
        UrlBox.Text = template.ApiUrl;
        KeyBox.Password = "";
        ModelsBox.Text = string.Join("\n",
            template.ModelIds.Select(modelId => $"{modelId} | {modelId}"));
        NoteBox.Text = template.Note;
        ErrorText.Text = "";
    }

    private static List<ProviderModel> ParseModels(
        string text,
        Provider? existing)
    {
        var previous = existing?.Models.ToDictionary(
            model => model.ModelName,
            StringComparer.OrdinalIgnoreCase);
        var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        var models = new List<ProviderModel>();
        foreach (var raw in text.Split('\n'))
        {
            var line = raw.Trim();
            if (line.Length == 0)
            {
                continue;
            }
            var parts = line.Split('|', 2, StringSplitOptions.TrimEntries);
            var modelName = parts[0].Trim();
            if (modelName.Length == 0 || !seen.Add(modelName))
            {
                continue;
            }
            var displayName = parts.Length > 1 && parts[1].Trim().Length > 0
                ? parts[1].Trim()
                : modelName;
            ProviderModel? previousModel = null;
            previous?.TryGetValue(modelName, out previousModel);
            models.Add(new ProviderModel
            {
                Id = previousModel?.Id ?? Guid.NewGuid(),
                Name = displayName,
                ModelName = modelName,
                IsEnabled = previousModel?.IsEnabled ?? true
            });
        }
        return models;
    }

    private void OkButton_Click(object sender, RoutedEventArgs e)
    {
        ErrorText.Text = "";
        var name = NameBox.Text.Trim();
        if (name.Length == 0)
        {
            ErrorText.Text = "请填写服务商名称。";
            return;
        }
        var typeChoice = TypeBox.SelectedItem as EngineTypeChoice;
        if (typeChoice is null)
        {
            ErrorText.Text = "请选择协议类型。";
            return;
        }
        var url = UrlBox.Text.Trim();
        var checkUrl = url.Replace("{{MODEL}}", "model", StringComparison.Ordinal);
        if (!Uri.TryCreate(checkUrl, UriKind.Absolute, out var uri)
            || (uri.Scheme != Uri.UriSchemeHttp && uri.Scheme != Uri.UriSchemeHttps))
        {
            ErrorText.Text = "API 地址需要是 http(s) 开头的完整网址。";
            return;
        }
        var models = ParseModels(ModelsBox.Text, _original);
        if (typeChoice.Value != EngineType.DeepL && models.Count == 0)
        {
            ErrorText.Text = "请至少填写一个模型。";
            return;
        }

        var provider = new Provider
        {
            Id = _original?.Id ?? Guid.NewGuid(),
            Name = name,
            Type = typeChoice.Value,
            ApiUrl = url,
            ApiKey = KeyBox.Password.Trim(),
            IsEnabled = _original?.IsEnabled ?? true,
            Models = models,
            Note = NoteBox.Text.Trim(),
            Website = _original?.Website ?? ""
        };
        Result = provider;
        DialogResult = true;
        Close();
    }

    private void CancelButton_Click(object sender, RoutedEventArgs e)
    {
        DialogResult = false;
        Close();
    }
}
