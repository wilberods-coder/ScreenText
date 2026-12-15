using System;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Imaging;
using System.IO;
using System.Linq;
using System.Threading.Tasks;
using Windows.Foundation;
using Windows.Globalization;
using Windows.Graphics.Imaging;
using Windows.Media.Ocr;
using Windows.Storage.Streams;

namespace ScreenText
{
    internal static class OcrService
    {
        public static IList<Language> Languages()
        {
            return OcrEngine.AvailableRecognizerLanguages
                .OrderBy(x => x.LanguageTag.StartsWith("ru", StringComparison.OrdinalIgnoreCase) ? 0 : 1)
                .ThenBy(x => x.DisplayName, StringComparer.CurrentCultureIgnoreCase)
                .ToList();
        }

        public static async Task<string> ReadAsync(Bitmap selection, Language language)
        {
            var engine = OcrEngine.TryCreateFromLanguage(language);
            if (engine == null)
                throw new InvalidOperationException("Windows не смогла открыть выбранный язык распознавания.");

            using (var png = new MemoryStream())
            using (var input = new InMemoryRandomAccessStream())
            {
                SaveForOcr(selection, png, (int)OcrEngine.MaxImageDimension);
                using (var writer = new DataWriter(input))
                {
                    writer.WriteBytes(png.ToArray());
                    await ToTask(writer.StoreAsync());
                    writer.DetachStream();
                }

                input.Seek(0);
                var decoder = await ToTask(BitmapDecoder.CreateAsync(input));
                using (var bitmap = await ToTask(decoder.GetSoftwareBitmapAsync(
                    BitmapPixelFormat.Bgra8, BitmapAlphaMode.Premultiplied)))
                {
                    var result = await ToTask(engine.RecognizeAsync(bitmap));
                    return string.Join(Environment.NewLine, result.Lines.Select(line => line.Text)).Trim();
                }
            }
        }

        private static Task<T> ToTask<T>(IAsyncOperation<T> operation)
        {
            // Use the installed split WinRT metadata when building with the Windows compiler.
            var completion = new TaskCompletionSource<T>(TaskCreationOptions.RunContinuationsAsynchronously);
            operation.Completed = (finished, state) =>
            {
                try
                {
                    if (state == AsyncStatus.Canceled)
                        completion.TrySetCanceled();
                    else
                        completion.TrySetResult(finished.GetResults());
                }
                catch (Exception ex)
                {
                    completion.TrySetException(ex);
                }
            };
            return completion.Task;
        }

        private static void SaveForOcr(Bitmap image, Stream destination, int maxDimension)
        {
            int largestSide = Math.Max(image.Width, image.Height);
            double scale = Math.Min(1.0, (double)maxDimension / largestSide);
            if (image.Height < 400 && largestSide <= maxDimension / 2)
                scale = 2.0;

            if (scale == 1.0)
            {
                image.Save(destination, ImageFormat.Png);
                return;
            }

            int width = Math.Max(1, (int)(image.Width * scale));
            int height = Math.Max(1, (int)(image.Height * scale));
            using (var resized = new Bitmap(width, height, PixelFormat.Format32bppRgb))
            using (var graphics = Graphics.FromImage(resized))
            {
                graphics.InterpolationMode = System.Drawing.Drawing2D.InterpolationMode.HighQualityBicubic;
                graphics.DrawImage(image, 0, 0, width, height);
                resized.Save(destination, ImageFormat.Png);
            }
        }
    }
}
