using System.Text.Json;

namespace Tiptop;

/// Where the devices stand in their pictures, for the shadow under them. The same as `readFloors` in `DeviceArt.kt`.
static class Floor
{
    /// The lower edge of each shape in every picture of its turn, as fractions of the picture's height and the same for all
    /// finishes: `{"laptop-pro": [16 numbers], ...}`. What can't be read is left out.
    public static Dictionary<string, double[]> Read(ReadOnlyMemory<byte> json, int frames)
    {
        var floors = new Dictionary<string, double[]>();
        try
        {
            using var file = JsonDocument.Parse(json);
            if (file.RootElement.ValueKind != JsonValueKind.Object) return floors;
            foreach (var shape in file.RootElement.EnumerateObject())
            {
                if (shape.Value.ValueKind != JsonValueKind.Array) continue;
                // What isn't a number counts as 0, which is no edge.
                double[] edges = [.. shape.Value.EnumerateArray().Select(edge => edge.ValueKind == JsonValueKind.Number && edge.TryGetDouble(out var number) ? number : 0)];
                if (edges.Length == frames && edges.All(edge => edge is > 0 and <= 1)) floors[shape.Name] = edges;
            }
            return floors;
        }
        // The second: a name that isn't text.
        catch (Exception error) when (error is JsonException or InvalidOperationException) { return []; }
    }

    /// The middle of the shadow: a little under the lower edge of the device. Without one, where most of them stand.
    public static double Shadow(double? edge) => edge is { } at ? at + 0.02 : 0.895;
}
