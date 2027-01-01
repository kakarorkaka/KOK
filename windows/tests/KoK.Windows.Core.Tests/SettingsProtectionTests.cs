using KoK.Windows.Core;

namespace KoK.Windows.Core.Tests;

public sealed class SettingsProtectionTests
{
    [Fact]
    public void MigrateLegacyAndRoundTripWithoutChangingIdentity()
    {
        var directory = Directory.CreateTempSubdirectory("kok-settings-");
        try
        {
            var path = Path.Combine(directory.FullName, "settings.json");
            var id = Guid.NewGuid().ToString();
            var legacy = AppSettings.CreateDefault();
            legacy.InstallId = id;
            legacy.Providers.Add(new Provider { Name = "Custom", ApiKey = "fake-private-value" });
            File.WriteAllText(path, KoKJson.Serialize(legacy));
            var migrated = new SettingsStore(path);
            Assert.Equal(id, migrated.Settings.InstallId);
            if (OperatingSystem.IsWindows())
            {
                var saved = File.ReadAllText(path);
                Assert.Contains("protectedSettingsV1", saved);
                Assert.DoesNotContain("fake-private-value", saved);
                Assert.DoesNotContain(id, saved);
            }
            var reopened = new SettingsStore(path);
            Assert.Equal(id, reopened.Settings.InstallId);
            Assert.Contains(reopened.Settings.Providers, p => p.ApiKey == "fake-private-value");
        }
        finally { directory.Delete(recursive: true); }
    }
}
