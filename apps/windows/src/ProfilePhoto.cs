using System.Runtime.InteropServices.WindowsRuntime;
using Microsoft.UI.Xaml.Media.Imaging;
using Windows.Foundation;
using Windows.Graphics.Imaging;
using Windows.Storage.Streams;

namespace Tiptop;

/// The owner's picture: a small square JPEG, the same as `ProfilePhoto` in Swift.
static class ProfilePhoto
{
    public const uint Side = 256;
    public const int Largest = 64 * 1024;

    /// The middle of any picture. Leaves out everything else in the file, such as where it was taken. Null if it can't be read.
    public static async Task<byte[]?> Make(IRandomAccessStream picture)
    {
        try
        {
            var decoder = await BitmapDecoder.CreateAsync(picture);
            // One much longer than wide would need a lot of memory for a middle that shows nothing.
            var (shorter, longer) = (Math.Min(decoder.PixelWidth, decoder.PixelHeight), Math.Max(decoder.PixelWidth, decoder.PixelHeight));
            if (shorter == 0 || (ulong)longer * Side / shorter > 8192) return null;
            var pixels = await Square(decoder, BitmapAlphaMode.Straight);
            // Pictures may be see-through. This one lies on white.
            for (var i = 0; i < pixels.Length; i += 4)
            {
                var alpha = pixels[i + 3];
                for (var part = i; part < i + 3; part++) pixels[part] = (byte)((pixels[part] * alpha + 255 * (255 - alpha)) / 255);
                pixels[i + 3] = 255;
            }
            foreach (var quality in (double[])[0.85, 0.6, 0.3])
            {
                using var file = new InMemoryRandomAccessStream();
                var how = new BitmapPropertySet { ["ImageQuality"] = new BitmapTypedValue(quality, PropertyType.Single) };
                var encoder = await BitmapEncoder.CreateAsync(BitmapEncoder.JpegEncoderId, file, how);
                encoder.SetPixelData(BitmapPixelFormat.Bgra8, BitmapAlphaMode.Ignore, Side, Side, 96, 96, pixels);
                await encoder.FlushAsync();
                if (file.Size > Largest) continue;
                var bytes = new byte[file.Size];
                await file.GetInputStreamAt(0).ReadAsync(bytes.AsBuffer(), (uint)bytes.Length, InputStreamOptions.None);
                return bytes;
            }
        }
        // Windows says what is wrong with a file in many ways.
        catch (Exception) { }
        return null;
    }

    /// One that came from the server, which may say it is huge. Call it on the window's thread, which alone may make bitmaps.
    public static async Task<WriteableBitmap?> Read(byte[] photo)
    {
        if (photo.Length > Largest) return null;
        try
        {
            using var stream = new MemoryStream(photo).AsRandomAccessStream();
            var decoder = await BitmapDecoder.CreateAsync(BitmapDecoder.JpegDecoderId, stream);
            if (Math.Max(decoder.PixelWidth, decoder.PixelHeight) > 1024 || Math.Min(decoder.PixelWidth, decoder.PixelHeight) == 0) return null;
            var bitmap = new WriteableBitmap((int)Side, (int)Side);
            (await Square(decoder, BitmapAlphaMode.Premultiplied)).CopyTo(bitmap.PixelBuffer);
            bitmap.Invalidate();
            return bitmap;
        }
        catch (Exception) { return null; }
    }

    static async Task<byte[]> Square(BitmapDecoder decoder, BitmapAlphaMode alpha)
    {
        var scale = (double)Side / Math.Min(decoder.PixelWidth, decoder.PixelHeight);
        var (width, height) = (Math.Max(Side, (uint)Math.Ceiling(decoder.PixelWidth * scale)), Math.Max(Side, (uint)Math.Ceiling(decoder.PixelHeight * scale)));
        // The middle stays the middle when a phone's picture is turned upright.
        var way = new BitmapTransform
        {
            ScaledWidth = width, ScaledHeight = height, InterpolationMode = BitmapInterpolationMode.Fant,
            Bounds = new BitmapBounds { X = (width - Side) / 2, Y = (height - Side) / 2, Width = Side, Height = Side },
        };
        var data = await decoder.GetPixelDataAsync(BitmapPixelFormat.Bgra8, alpha, way, ExifOrientationMode.RespectExifOrientation, ColorManagementMode.ColorManageToSRgb);
        return data.DetachPixelData();
    }
}
