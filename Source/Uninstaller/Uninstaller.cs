using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Text;
using System.Windows.Forms;

[assembly: System.Reflection.AssemblyTitle("Удаление ScreenText")]
[assembly: System.Reflection.AssemblyProduct("ScreenText")]
[assembly: System.Reflection.AssemblyVersion("1.0.0.0")]
[assembly: System.Reflection.AssemblyFileVersion("1.0.0.0")]

internal sealed class Part
{
    public int Number;
    public string Type;
    public long Size;
}

internal sealed class Plan
{
    public int Disk;
    public string EspPath;
    public readonly List<Part> Linux = new List<Part>();
    public Part Boot;
    public readonly List<string> Entries = new List<string>();
    public string WindowsEntry;
    public bool EspDir;
    public bool Stage;
    public bool Payload;
    public bool Logs;

    public bool Any
    {
        get { return Linux.Count > 0 || Boot != null || EspDir || Stage; }
    }
}

internal static class Program
{
    private const string RootType = "4f68bce3-e8cd-4db1-96e7-fbcaf984b709";
    private const string LinuxType = "0fc63daf-8483-4772-8e79-3d69d8477de4";
    private const string BootType = "bc13c2ff-59e6-4262-a352-b275fd6f7172";
    private const string EfiType = "c12a7328-f81f-11d2-ba4b-00a0c93ec93b";

    private static readonly string[] EspDirs = { "EFI\\ScreenText", "EFI\\FurrOS" };
    private static readonly string[] EntryNames = { "screentext.conf", "furros.conf" };
    private static readonly string[] DataFiles =
        { "install.log", "payload.log", "furros-install.log", "furros-install.plan.json", "uninstall.log" };

    private static readonly string DataDir = Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData), "ScreenText");
    private static readonly string LogPath = Path.Combine(DataDir, "uninstall.log");

    [STAThread]
    private static void Main()
    {
        Application.EnableVisualStyles();
        Application.SetCompatibleTextRenderingDefault(false);
        Application.Run(new Window());
    }

    public static void Log(string text)
    {
        try
        {
            Directory.CreateDirectory(DataDir);
            File.AppendAllText(LogPath, DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss") + " " + text + "\r\n",
                new UTF8Encoding(true));
        }
        catch (Exception) { }
    }

    public static string RunPs(string script)
    {
        ProcessStartInfo info = new ProcessStartInfo
        {
            FileName = Path.Combine(Environment.SystemDirectory, "WindowsPowerShell\\v1.0\\powershell.exe"),
            Arguments = "-NoProfile -NonInteractive -ExecutionPolicy Bypass -EncodedCommand " +
                        Convert.ToBase64String(Encoding.Unicode.GetBytes(script)),
            UseShellExecute = false,
            CreateNoWindow = true,
            RedirectStandardOutput = true,
            RedirectStandardError = true,
            StandardOutputEncoding = Encoding.UTF8
        };
        using (Process process = Process.Start(info))
        {
            string text = process.StandardOutput.ReadToEnd();
            process.WaitForExit();
            return text.Trim();
        }
    }

    private static int RunExe(string file, string arguments)
    {
        ProcessStartInfo info = new ProcessStartInfo
        {
            FileName = file,
            Arguments = arguments,
            UseShellExecute = false,
            CreateNoWindow = true,
            RedirectStandardOutput = true,
            RedirectStandardError = true
        };
        using (Process process = Process.Start(info))
        {
            process.StandardOutput.ReadToEnd();
            process.WaitForExit();
            return process.ExitCode;
        }
    }

    public static Plan Inspect()
    {
        Plan plan = new Plan();
        string json = RunPs(
            "$ErrorActionPreference='Stop';" +
            "$c=Get-Partition -DriveLetter C;" +
            "$d=Get-Disk -Number $c.DiskNumber;" +
            "if ($d.PartitionStyle -ne 'GPT') { throw 'not gpt' };" +
            "$parts=@(Get-Partition -DiskNumber $d.Number | ForEach-Object {" +
            "  $v=@(Get-Volume -Partition $_ -ErrorAction SilentlyContinue);" +
            "  [pscustomobject]@{ n=$_.PartitionNumber; t=[string]$_.GptType; s=$_.Size; sys=$_.IsSystem; p=$(if($v.Count){[string]$v[0].Path}else{''}) } });" +
            "[pscustomobject]@{ disk=$d.Number; parts=$parts } | ConvertTo-Json -Depth 4 -Compress");

        if (json.Length == 0) throw new Exception("не удалось прочитать разметку диска");
        System.Web.Script.Serialization.JavaScriptSerializer serializer =
            new System.Web.Script.Serialization.JavaScriptSerializer();
        Dictionary<string, object> data = (Dictionary<string, object>)serializer.DeserializeObject(json);
        plan.Disk = Convert.ToInt32(data["disk"]);

        object[] parts = (object[])data["parts"];
        foreach (object item in parts)
        {
            Dictionary<string, object> row = (Dictionary<string, object>)item;
            string type = Convert.ToString(row["t"]).Trim('{', '}').ToLowerInvariant();
            Part part = new Part
            {
                Number = Convert.ToInt32(row["n"]),
                Type = type,
                Size = Convert.ToInt64(row["s"])
            };
            if (type == EfiType)
            {
                plan.EspPath = Convert.ToString(row["p"]);
            }
            else if (type == BootType)
            {
                plan.Boot = part;
            }
            else if (type == RootType || type == LinuxType)
            {
                plan.Linux.Add(part);
            }
        }

        List<string> entries = ReadFirmware();
        foreach (string[] block in Blocks(entries))
        {
            bool windows = false;
            foreach (string line in block)
                if (line.Trim().StartsWith("path", StringComparison.OrdinalIgnoreCase) &&
                    line.IndexOf("bootmgfw.efi", StringComparison.OrdinalIgnoreCase) >= 0) windows = true;
            if (windows) plan.WindowsEntry = block[0];
            foreach (string line in block)
                if (line.Trim().StartsWith("path", StringComparison.OrdinalIgnoreCase) &&
                    line.IndexOf("\\EFI\\ScreenText\\", StringComparison.OrdinalIgnoreCase) >= 0)
                {
                    plan.Entries.Add(block[0]);
                    break;
                }
        }

        if (!string.IsNullOrEmpty(plan.EspPath))
        {
            foreach (string dir in EspDirs) if (Directory.Exists(Path.Combine(plan.EspPath, dir))) plan.EspDir = true;
        }
        plan.Stage = Directory.Exists(@"C:\FurrOS");
        plan.Payload = Directory.Exists(DataDir);
        foreach (string name in DataFiles) if (File.Exists(Path.Combine(DataDir, name))) plan.Logs = true;

        return plan;
    }

    private static List<string> ReadFirmware()
    {
        List<string> lines = new List<string>();
        foreach (string line in RunPs("bcdedit /enum '{fwbootmgr}'").Split('\n'))
            lines.Add(line.TrimEnd('\r'));
        return lines;
    }

    private static List<string[]> Blocks(List<string> lines)
    {
        List<string[]> blocks = new List<string[]>();
        List<string> current = new List<string>();
        foreach (string line in lines)
        {
            if (line.Trim().Length == 0)
            {
                if (current.Count > 0) { blocks.Add(current.ToArray()); current.Clear(); }
                continue;
            }
            current.Add(line);
        }
        if (current.Count > 0) blocks.Add(current.ToArray());
        return blocks;
    }

    private static string FindWindows(List<string> lines)
    {
        foreach (string[] block in Blocks(lines))
        {
            string id = null;
            bool windows = false;
            foreach (string line in block)
            {
                string text = line.Trim();
                int start = text.IndexOf('{');
                int end = text.IndexOf('}');
                if (id == null && start >= 0 && end > start) id = text.Substring(start, end - start + 1);
                if (text.StartsWith("path", StringComparison.OrdinalIgnoreCase) &&
                    text.IndexOf("bootmgfw.efi", StringComparison.OrdinalIgnoreCase) >= 0) windows = true;
            }
            if (windows) return id;
        }
        return null;
    }

    public static string Describe(Plan plan)
    {
        StringBuilder text = new StringBuilder();
        long size = 0;
        foreach (Part part in plan.Linux) size += part.Size;
        if (plan.Linux.Count > 0)
            text.AppendLine("• разделы второй системы: " + plan.Linux.Count + " шт., " +
                            Math.Round(size / 1073741824.0, 1) + " ГБ");
        if (plan.Boot != null) text.AppendLine("• служебный раздел загрузчика, 340 МБ");
        if (plan.Entries.Count > 0) text.AppendLine("• записей загрузки в UEFI: " + plan.Entries.Count);
        if (plan.EspDir) text.AppendLine("• файлы загрузчика на EFI-разделе");
        if (plan.Stage) text.AppendLine("• папка C:\\FurrOS с образом");
        if (plan.Payload) text.AppendLine("• служебные файлы и журналы в ProgramData");
        if (text.Length == 0) text.Append("Нечего удалять: следов установки не найдено.");
        return text.ToString();
    }

    public static void Execute(Plan plan, Action<string> report)
    {
        try
        {
            if (!string.IsNullOrEmpty(plan.WindowsEntry) && plan.Entries.Count > 0)
            {
                RunPs("bcdedit /set '{fwbootmgr}' bootsequence " + plan.WindowsEntry);
                StringBuilder order = new StringBuilder();
                order.Append(plan.WindowsEntry);
                foreach (string entry in plan.Entries) order.Append(" " + entry);
                RunPs("bcdedit /set '{fwbootmgr}' displayorder " + order);
                report("Порядок загрузки вернули Windows");
            }
            foreach (string entry in plan.Entries)
            {
                RunPs("bcdedit /delete " + entry + " /cleanup");
                Log("deleted entry " + entry);
            }
            if (plan.Entries.Count > 0) report("Записи загрузки удалены");

            foreach (Part part in plan.Linux) DeletePartition(plan.Disk, part);
            if (plan.Linux.Count > 0) report("Разделы удалены");
            if (plan.Boot != null)
            {
                DeletePartition(plan.Disk, plan.Boot);
                report("Служебный раздел удалён");
            }

            if (plan.EspDir)
            {
                try
                {
                    foreach (string dir in EspDirs)
                    {
                        string full = Path.Combine(plan.EspPath, dir);
                        if (Directory.Exists(full)) Directory.Delete(full, true);
                    }
                    string loader = Path.Combine(plan.EspPath, "loader");
                    string dirs = Path.Combine(loader, "entries");
                    foreach (string name in EntryNames)
                    {
                        string entry = Path.Combine(dirs, name);
                        if (File.Exists(entry)) File.Delete(entry);
                    }
                    string conf = Path.Combine(loader, "loader.conf");
                    if (File.Exists(conf) &&
                        EntryNames.Any(n => File.ReadAllText(conf).IndexOf(n, StringComparison.OrdinalIgnoreCase) >= 0))
                        File.Delete(conf);
                    string entries = Path.Combine(loader, "entries");
                    if (Directory.Exists(entries) && Directory.GetFileSystemEntries(entries).Length == 0)
                        Directory.Delete(entries);
                    if (Directory.Exists(loader) && Directory.GetFileSystemEntries(loader).Length == 0)
                        Directory.Delete(loader);
                    report("Файлы загрузчика удалены");
                }
                catch (Exception error)
                {
                    report("EFI: " + error.Message);
                    Log("esp: " + error);
                }
            }

            if (plan.Stage)
            {
                try { Directory.Delete(@"C:\FurrOS", true); }
                catch (Exception error) { report("C:\\FurrOS: " + error.Message); }
            }
            foreach (string name in DataFiles)
            {
                if (name == "uninstall.log") continue;
                string file = Path.Combine(DataDir, name);
                if (File.Exists(file)) File.Delete(file);
            }
            string payload = Path.Combine(DataDir, "Payload");
            if (Directory.Exists(payload)) Directory.Delete(payload, true);

            RunExe(Path.Combine(Environment.SystemDirectory, "powercfg.exe"), "/h on");
            report("Готово. Гибернация включена, загрузка возвращена Windows.");
        }
        catch (Exception error)
        {
            Log("failed: " + error);
            report("Ошибка: " + error.Message);
        }
    }

    private static void DeletePartition(int disk, Part part)
    {
        string script = Path.GetTempFileName();
        try
        {
            File.WriteAllText(script,
                "select disk " + disk + "\r\nselect partition " + part.Number +
                "\r\ndelete partition override\r\nrescan\r\n", new ASCIIEncoding());
            int code = RunExe(Path.Combine(Environment.SystemDirectory, "diskpart.exe"), "/s \"" + script + "\"");
            Log("deleted partition " + part.Number + " code " + code);
            System.Threading.Thread.Sleep(700);
        }
        finally
        {
            try { File.Delete(script); } catch (Exception) { }
        }
    }
}

internal sealed class Window : Form
{
    private readonly Label body = new Label();
    private readonly Button go = new Button();
    private readonly Button cancel = new Button();
    private readonly Label state = new Label();
    private Plan plan;

    public Window()
    {
        Text = "Удаление ScreenText";
        ClientSize = new System.Drawing.Size(560, 340);
        FormBorderStyle = FormBorderStyle.FixedSingle;
        MaximizeBox = false;
        StartPosition = FormStartPosition.CenterScreen;
        Font = new System.Drawing.Font("Segoe UI", 9f);

        Label title = new Label
        {
            Text = "Удалить вторую систему и вернуть загрузку Windows?",
            Font = new System.Drawing.Font("Segoe UI", 13f, System.Drawing.FontStyle.Bold),
            AutoSize = false,
            Bounds = new System.Drawing.Rectangle(20, 16, 520, 30)
        };
        body.Bounds = new System.Drawing.Rectangle(20, 52, 520, 170);
        body.AutoSize = false;
        state.Bounds = new System.Drawing.Rectangle(20, 226, 520, 60);
        state.ForeColor = System.Drawing.Color.DimGray;
        go.Text = "Удалить";
        go.Bounds = new System.Drawing.Rectangle(300, 292, 110, 32);
        go.Enabled = false;
        go.Click += Delete;
        cancel.Text = "Отмена";
        cancel.Bounds = new System.Drawing.Rectangle(420, 292, 110, 32);
        cancel.Click += delegate { Close(); };

        Controls.AddRange(new Control[] { title, body, state, go, cancel });
        FormClosing += delegate { if (!go.Enabled) cancel.Enabled = false; };
        Load += Scan;
    }

    private void Scan(object sender, EventArgs e)
    {
        body.Text = "Проверяю разметку диска…";
        Application.DoEvents();
        try
        {
            plan = Program.Inspect();
            body.Text = "Будет удалено:\r\n\r\n" + Program.Describe(plan) +
                        "\r\nФайлы внутри второй системы будут потеряны безвозвратно.";
            go.Enabled = plan.Any;
            state.Text = plan.Any ? "Windows и его разделы не затрагиваются." : string.Empty;
        }
        catch (Exception error)
        {
            body.Text = "Не удалось проверить систему:\r\n" + error.Message;
        }
    }

    private void Delete(object sender, EventArgs e)
    {
        if (MessageBox.Show("Удалить перечисленное? Отменить будет нельзя.",
                "Удаление ScreenText", MessageBoxButtons.YesNo, MessageBoxIcon.Warning) != DialogResult.Yes)
            return;

        go.Enabled = false;
        cancel.Enabled = false;
        body.Text = Program.Describe(plan);
        state.Text = "Работаю…";
        Application.DoEvents();

        Program.Log("start");
        Program.Execute(plan, delegate (string text)
        {
            state.Text = text;
            Application.DoEvents();
        });
        Program.Log("done");

        go.Text = "Закрыть";
        go.Enabled = true;
        go.Click -= Delete;
        go.Click += delegate { Close(); };
        state.ForeColor = System.Drawing.Color.Black;
        cancel.Visible = false;
    }
}
