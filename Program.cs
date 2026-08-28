using System.Net.Http.Headers;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;
using Microsoft.Win32;

const string EnvFileName = "work_pc_ha.env";
const string MicrophoneRegistryPath = @"Software\Microsoft\Windows\CurrentVersion\CapabilityAccessManager\ConsentStore\microphone";
const string WebcamRegistryPath = @"Software\Microsoft\Windows\CurrentVersion\CapabilityAccessManager\ConsentStore\webcam";

var exeDirectory = AppContext.BaseDirectory;
var envPath = Path.Combine(exeDirectory, EnvFileName);

if (!File.Exists(envPath))
{
    Console.Error.WriteLine($"Missing config file: {envPath}");
    return 1;
}

var config = LoadEnvFile(envPath);

if (!TryGetRequired(config, "HA_URL", out var haUrl) ||
    !TryGetRequired(config, "HA_ENTITY", out var haEntity) ||
    !TryGetRequired(config, "HA_TOKEN", out var haToken) ||
    !TryGetRequired(config, "POLL_INTERVAL_SECONDS", out var pollIntervalRaw))
{
    return 1;
}

if (!int.TryParse(pollIntervalRaw, out var pollIntervalSeconds) || pollIntervalSeconds <= 0)
{
    Console.Error.WriteLine("Invalid POLL_INTERVAL_SECONDS. Expected a positive integer.");
    return 1;
}

var callAppIdentifiers = new[]
{
    "MSTeams_8wekyb3d8bbwe",
    "msedge.exe",
    "chrome.exe",
    "zoom.exe"
};

var endpoint = $"{haUrl.TrimEnd('/')}/api/states/{haEntity}";
using var httpClient = new HttpClient();
httpClient.DefaultRequestHeaders.Authorization = new AuthenticationHeaderValue("Bearer", haToken);

string? lastSentPayload = null;

Console.WriteLine("Work PC HA agent started");
Console.WriteLine($"Endpoint: {endpoint}");
Console.WriteLine($"Config: {envPath}");

while (true)
{
    var microphoneApps = GetActiveApps(MicrophoneRegistryPath);
    var webcamApps = GetActiveApps(WebcamRegistryPath);
    var allApps = microphoneApps
        .Concat(webcamApps)
        .Distinct(StringComparer.OrdinalIgnoreCase)
        .OrderBy(app => app, StringComparer.OrdinalIgnoreCase)
        .ToArray();

    var inCall = allApps.Any(activeApp =>
        callAppIdentifiers.Any(callApp =>
            activeApp.Contains(callApp, StringComparison.OrdinalIgnoreCase)));

    var payload = new HomeAssistantState(
        State: inCall ? "on_call" : "idle",
        Attributes: new HomeAssistantAttributes(
            InCall: inCall,
            MicrophoneInUse: microphoneApps.Count > 0,
            CameraInUse: webcamApps.Count > 0,
            Apps: allApps));

    var body = JsonSerializer.Serialize(payload, HomeAssistantJsonContext.Default.HomeAssistantState);

    if (!string.Equals(body, lastSentPayload, StringComparison.Ordinal))
    {
        try
        {
            using var request = new HttpRequestMessage(HttpMethod.Post, endpoint)
            {
                Content = new StringContent(body, Encoding.UTF8, "application/json")
            };

            using var response = await httpClient.SendAsync(request);
            response.EnsureSuccessStatusCode();

            Console.WriteLine($"{DateTime.Now:HH:mm:ss} sent: {body}");
            lastSentPayload = body;
        }
        catch (Exception ex)
        {
            Console.WriteLine($"{DateTime.Now:HH:mm:ss} ERROR: {ex.Message}");
        }
    }

    await Task.Delay(TimeSpan.FromSeconds(pollIntervalSeconds));
}

static Dictionary<string, string> LoadEnvFile(string path)
{
    var values = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);

    foreach (var rawLine in File.ReadLines(path))
    {
        var line = rawLine.Trim();

        if (line.Length == 0 || line.StartsWith('#'))
        {
            continue;
        }

        var separatorIndex = line.IndexOf('=');
        if (separatorIndex <= 0)
        {
            continue;
        }

        var key = line[..separatorIndex].Trim();
        var value = line[(separatorIndex + 1)..].Trim();

        if (key.Length == 0)
        {
            continue;
        }

        values[key] = value;
    }

    return values;
}

static bool TryGetRequired(IReadOnlyDictionary<string, string> config, string key, out string value)
{
    if (config.TryGetValue(key, out var found) && !string.IsNullOrWhiteSpace(found))
    {
        value = found;
        return true;
    }

    Console.Error.WriteLine($"Missing required config variable: {key}");
    value = string.Empty;
    return false;
}

static HashSet<string> GetActiveApps(string registryPath)
{
    var activeApps = new HashSet<string>(StringComparer.OrdinalIgnoreCase);

    using var root = Registry.CurrentUser.OpenSubKey(registryPath);
    if (root is null)
    {
        return activeApps;
    }

    CollectActiveApps(root, activeApps);
    return activeApps;
}

static void CollectActiveApps(RegistryKey key, ISet<string> activeApps)
{
    TryAddIfActive(key, activeApps);

    foreach (var subKeyName in key.GetSubKeyNames())
    {
        try
        {
            using var subKey = key.OpenSubKey(subKeyName);
            if (subKey is not null)
            {
                CollectActiveApps(subKey, activeApps);
            }
        }
        catch
        {
            // Ignore unreadable subkeys and continue scanning.
        }
    }
}

static void TryAddIfActive(RegistryKey key, ISet<string> activeApps)
{
    try
    {
        var stopValue = key.GetValue("LastUsedTimeStop");
        if (IsZero(stopValue))
        {
            activeApps.Add(key.Name.Split('\\').Last());
        }
    }
    catch
    {
        // Ignore unexpected registry value formats and continue scanning.
    }
}

static bool IsZero(object? value) =>
    value switch
    {
        null => false,
        int number => number == 0,
        long number => number == 0,
        uint number => number == 0,
        ulong number => number == 0,
        byte number => number == 0,
        byte[] bytes when bytes.Length > 0 => bytes.All(b => b == 0),
        string text when long.TryParse(text, out var parsed) => parsed == 0,
        _ => false
    };

internal sealed record HomeAssistantState(
    [property: JsonPropertyName("state")] string State,
    [property: JsonPropertyName("attributes")] HomeAssistantAttributes Attributes);

internal sealed record HomeAssistantAttributes(
    [property: JsonPropertyName("in_call")] bool InCall,
    [property: JsonPropertyName("microphone_in_use")] bool MicrophoneInUse,
    [property: JsonPropertyName("camera_in_use")] bool CameraInUse,
    [property: JsonPropertyName("apps")] IReadOnlyList<string> Apps);

[JsonSerializable(typeof(HomeAssistantState))]
internal partial class HomeAssistantJsonContext : JsonSerializerContext
{
}
