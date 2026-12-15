using System;
using System.Reflection;
using System.Threading;
using System.Windows.Forms;

[assembly: AssemblyTitle("Текст с экрана")]
[assembly: AssemblyProduct("Текст с экрана")]
[assembly: AssemblyDescription("Распознавание и копирование текста с экрана")]
[assembly: AssemblyVersion("1.0.0.0")]
[assembly: AssemblyFileVersion("1.0.0.0")]

namespace ScreenText
{
    internal static class Program
    {
        [STAThread]
        private static void Main()
        {
            Application.EnableVisualStyles();
            Application.SetCompatibleTextRenderingDefault(false);

            bool firstInstance;
            using (var instance = new Mutex(true, @"Local\ScreenText.47F73069", out firstInstance))
            {
                if (!firstInstance)
                {
                    MessageBox.Show("Приложение уже открыто. Найди его окно или значок рядом с часами.",
                        "Текст с экрана", MessageBoxButtons.OK, MessageBoxIcon.Information);
                    return;
                }

                Application.Run(new MainForm());
            }
        }
    }
}
