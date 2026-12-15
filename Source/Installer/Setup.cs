using System;
using System.Diagnostics;
using System.IO;
using System.Reflection;
using System.Windows.Forms;

[assembly: AssemblyTitle("Установка «Текст с экрана»")]
[assembly: AssemblyProduct("Текст с экрана")]
[assembly: AssemblyVersion("1.0.0.0")]
[assembly: AssemblyFileVersion("1.0.0.0")]

internal static class Setup
{
    private const string Title = "Установка «Текст с экрана»";

    [STAThread]
    private static int Main()
    {
        Application.EnableVisualStyles();
        if (MessageBox.Show("Установить «Текст с экрана» для всех пользователей этого компьютера?",
            Title, MessageBoxButtons.OKCancel, MessageBoxIcon.Question) != DialogResult.OK)
            return 1602;

        try
        {
            int code = Install();
            if (code == 0 || code == 3010)
            {
                string message = "Готово. Запусти ScreenText из меню «Пуск».";
                if (code == 3010)
                    message += Environment.NewLine + "Для завершения установки Windows просит перезагрузку.";
                MessageBox.Show(message, Title, MessageBoxButtons.OK, MessageBoxIcon.Information);
            }
            else if (code != 1602)
            {
                MessageBox.Show("Установка завершилась с кодом Windows Installer " + code + ".",
                    Title, MessageBoxButtons.OK, MessageBoxIcon.Error);
            }

            return code;
        }
        catch (Exception ex)
        {
            MessageBox.Show("Не удалось запустить установку. " + ex.Message,
                Title, MessageBoxButtons.OK, MessageBoxIcon.Error);
            return 1;
        }
    }

    private static int Install()
    {
        string programFiles = Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles);
        string workingDirectory = Path.Combine(programFiles, "ScreenText-Setup-" + Guid.NewGuid().ToString("N"));
        string msi = Path.Combine(workingDirectory, "ScreenText.msi");
        Directory.CreateDirectory(workingDirectory);

        try
        {
            using (var payload = Assembly.GetExecutingAssembly().GetManifestResourceStream("ScreenText.msi"))
            using (var file = new FileStream(msi, FileMode.CreateNew, FileAccess.Write))
                payload.CopyTo(file);

            var startInfo = new ProcessStartInfo
            {
                FileName = Path.Combine(Environment.SystemDirectory, "msiexec.exe"),
                Arguments = "/i \"" + msi + "\" /qb! /norestart",
                WorkingDirectory = workingDirectory,
                UseShellExecute = false
            };
            using (var process = Process.Start(startInfo))
            {
                process.WaitForExit();
                return process.ExitCode;
            }
        }
        finally
        {
            try
            {
                File.Delete(msi);
                Directory.Delete(workingDirectory);
            }
            catch (IOException) { }
            catch (UnauthorizedAccessException) { }
        }
    }
}
