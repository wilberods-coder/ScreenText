using System;
using System.Drawing;
using System.Linq;
using System.Runtime.InteropServices;
using System.Threading.Tasks;
using System.Windows.Forms;
using Windows.Globalization;

namespace ScreenText
{
    internal sealed class MainForm : Form
    {
        private const string Shortcut = "Ctrl + Shift + F8";
        private const int HotkeyId = 1;
        private const int WmHotkey = 0x0312;
        private const uint ModControl = 0x0002;
        private const uint ModShift = 0x0004;
        private const uint ModNoRepeat = 0x4000;
        private static readonly Color Ink = Color.FromArgb(21, 33, 54);
        private static readonly Color Muted = Color.FromArgb(79, 94, 118);
        private static readonly Color Accent = Color.FromArgb(28, 79, 191);
        private static readonly Color Canvas = Color.FromArgb(242, 245, 251);

        private readonly Button captureButton;
        private readonly Button copyButton;
        private readonly ComboBox languages;
        private readonly TextBox result;
        private readonly Label status;
        private readonly Label shortcutLabel;
        private readonly NotifyIcon tray;
        private readonly ToolStripMenuItem trayCapture;
        private readonly Icon appIcon;
        private readonly Font headingFont = new Font("Segoe UI", 26, FontStyle.Bold);
        private readonly Font labelFont = new Font("Segoe UI", 10, FontStyle.Bold);
        private bool hotkeyRegistered;
        private bool busy;

        public MainForm()
        {
            Text = "Текст с экрана";
            Font = SystemFonts.MessageBoxFont;
            AutoScaleMode = AutoScaleMode.Dpi;
            AutoScaleDimensions = new SizeF(96, 96);
            BackColor = Canvas;
            ForeColor = Ink;
            ClientSize = new Size(640, 465);
            MinimumSize = new Size(510, 420);
            StartPosition = FormStartPosition.CenterScreen;
            appIcon = Icon.ExtractAssociatedIcon(Application.ExecutablePath);
            Icon = appIcon;

            var layout = new TableLayoutPanel
            {
                ColumnCount = 1,
                RowCount = 7,
                Dock = DockStyle.Fill,
                Padding = new Padding(26, 22, 26, 19)
            };
            layout.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
            for (int i = 0; i < 7; i++)
                layout.RowStyles.Add(new RowStyle(i == 5 ? SizeType.Percent : SizeType.AutoSize, 100));
            Controls.Add(layout);

            var title = LabelFor("Текст с экрана", Ink);
            title.Font = headingFont;
            layout.Controls.Add(title, 0, 0);

            var description = LabelFor("Выдели фрагмент экрана, чтобы скопировать текст.", Muted);
            description.Margin = new Padding(0, 3, 0, 19);
            layout.Controls.Add(description, 0, 1);

            var actions = new TableLayoutPanel
            {
                ColumnCount = 2,
                RowCount = 2,
                AutoSize = true,
                AutoSizeMode = AutoSizeMode.GrowAndShrink,
                Dock = DockStyle.Fill,
                Margin = Padding.Empty
            };
            actions.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 48));
            actions.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 52));
            actions.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            actions.RowStyles.Add(new RowStyle(SizeType.Absolute, 38));
            var languageLabel = LabelFor("Язык распознавания", Ink);
            languageLabel.Font = labelFont;
            languageLabel.Margin = new Padding(0, 0, 0, 5);
            actions.Controls.Add(languageLabel, 0, 0);
            languages = new ComboBox
            {
                AccessibleName = languageLabel.Text,
                DropDownStyle = ComboBoxStyle.DropDownList,
                FormattingEnabled = true,
                Dock = DockStyle.Fill,
                Margin = new Padding(0, 4, 14, 0)
            };
            languages.Format += (sender, args) =>
            {
                var language = args.ListItem as Language;
                if (language != null)
                    args.Value = language.DisplayName;
            };
            actions.Controls.Add(languages, 0, 1);
            captureButton = ButtonFor("Выделить область", true);
            captureButton.Click += async (sender, args) => await CaptureAsync(true);
            actions.Controls.Add(captureButton, 1, 1);
            layout.Controls.Add(actions, 0, 2);

            shortcutLabel = LabelFor("Горячая клавиша   " + Shortcut, Muted);
            shortcutLabel.Margin = new Padding(0, 7, 0, 14);
            layout.Controls.Add(shortcutLabel, 0, 3);

            var resultHeading = LabelFor("Распознанный текст", Ink);
            resultHeading.Font = labelFont;
            resultHeading.Margin = new Padding(0, 0, 0, 6);
            layout.Controls.Add(resultHeading, 0, 4);

            result = new TextBox
            {
                AccessibleName = resultHeading.Text,
                BackColor = Color.White,
                ForeColor = Ink,
                BorderStyle = BorderStyle.FixedSingle,
                Multiline = true,
                ScrollBars = ScrollBars.Vertical,
                Dock = DockStyle.Fill,
                Margin = Padding.Empty
            };
            result.TextChanged += (sender, args) => copyButton.Enabled = !busy && result.TextLength > 0;
            layout.Controls.Add(result, 0, 5);

            var footer = new TableLayoutPanel
            {
                ColumnCount = 2,
                RowCount = 1,
                AutoSize = true,
                AutoSizeMode = AutoSizeMode.GrowAndShrink,
                Dock = DockStyle.Fill,
                Margin = new Padding(0, 13, 0, 0)
            };
            footer.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
            footer.ColumnStyles.Add(new ColumnStyle(SizeType.AutoSize));
            footer.RowStyles.Add(new RowStyle(SizeType.Absolute, 38));
            status = LabelFor("Готово к захвату.", Muted);
            status.Dock = DockStyle.Fill;
            status.TextAlign = ContentAlignment.MiddleLeft;
            status.Margin = new Padding(0, 0, 9, 0);
            footer.Controls.Add(status, 0, 0);
            copyButton = ButtonFor("Копировать", false);
            copyButton.Enabled = false;
            copyButton.Click += (sender, args) => CopyResult(false);
            footer.Controls.Add(copyButton, 1, 0);
            layout.Controls.Add(footer, 0, 6);

            var trayMenu = new ContextMenuStrip();
            trayMenu.Items.Add("Открыть", null, (sender, args) => OpenWindow());
            trayCapture = new ToolStripMenuItem("Выделить область");
            trayCapture.Click += async (sender, args) => await CaptureAsync(false);
            trayMenu.Items.Add(trayCapture);
            trayMenu.Items.Add(new ToolStripSeparator());
            trayMenu.Items.Add("Выход", null, (sender, args) => Close());
            tray = new NotifyIcon
            {
                Icon = appIcon,
                Text = Text,
                Visible = true,
                ContextMenuStrip = trayMenu
            };
            tray.DoubleClick += (sender, args) => OpenWindow();

            LoadLanguages();
        }

        protected override void OnHandleCreated(EventArgs e)
        {
            base.OnHandleCreated(e);
            hotkeyRegistered = RegisterHotKey(Handle, HotkeyId, ModControl | ModShift | ModNoRepeat, (uint)Keys.F8);
            shortcutLabel.Text = hotkeyRegistered ? "Горячая клавиша   " + Shortcut
                : "Сочетание " + Shortcut + " уже занято или недоступно.";
        }

        protected override void OnHandleDestroyed(EventArgs e)
        {
            if (hotkeyRegistered)
                UnregisterHotKey(Handle, HotkeyId);
            base.OnHandleDestroyed(e);
        }

        protected override void WndProc(ref Message message)
        {
            if (message.Msg == WmHotkey && message.WParam.ToInt32() == HotkeyId)
            {
                BeginInvoke(new Action(async () => await CaptureAsync(ActiveForm == this)));
                return;
            }

            base.WndProc(ref message);
        }

        protected override void Dispose(bool disposing)
        {
            if (disposing)
            {
                tray.Visible = false;
                tray.ContextMenuStrip.Dispose();
                tray.Dispose();
            }

            base.Dispose(disposing);
            if (disposing)
            {
                appIcon.Dispose();
                headingFont.Dispose();
                labelFont.Dispose();
            }
        }

        private void LoadLanguages()
        {
            try
            {
                var available = OcrService.Languages();
                languages.Items.AddRange(available.Cast<object>().ToArray());
                if (available.Count > 0)
                    languages.SelectedIndex = 0;
                else
                    status.Text = "Добавь языковой пакет с распознаванием текста в параметрах Windows.";
            }
            catch (Exception ex)
            {
                status.Text = "Распознавание Windows недоступно (" + ErrorCode(ex) + ").";
            }

            SetBusy(false);
        }

        private async Task CaptureAsync(bool fromWindow)
        {
            var language = languages.SelectedItem as Language;
            if (busy || language == null || IsDisposed)
                return;

            SetBusy(true);
            string previousStatus = status.Text;
            if (fromWindow)
                Hide();

            try
            {
                status.Text = "Выдели область на экране.";
                await Task.Delay(180);
                if (IsDisposed)
                    return;

                using (Bitmap selection = CaptureOverlay.SelectRegion())
                {
                    if (selection == null)
                    {
                        status.Text = previousStatus;
                        return;
                    }

                    status.Text = "Распознаю текст…";
                    string text = await Task.Run(() => OcrService.ReadAsync(selection, language));
                    if (IsDisposed)
                        return;

                    if (string.IsNullOrWhiteSpace(text))
                    {
                        SetStatus("Текст не найден. Попробуй другую область или язык.", !fromWindow);
                        return;
                    }

                    result.Text = text;
                    CopyResult(!fromWindow);
                }
            }
            catch (Exception ex)
            {
                if (!IsDisposed)
                    SetStatus("Не удалось распознать область (" + ErrorCode(ex) + ").", !fromWindow);
            }
            finally
            {
                if (!IsDisposed)
                {
                    SetBusy(false);
                    if (fromWindow)
                        OpenWindow();
                }
            }
        }

        private void CopyResult(bool notify)
        {
            try
            {
                Clipboard.SetDataObject(result.Text, true, 8, 50);
                SetStatus("Текст скопирован.", notify);
            }
            catch (ExternalException)
            {
                SetStatus("Буфер обмена занят. Нажми «Копировать» ещё раз.", notify);
            }
        }

        private void SetBusy(bool value)
        {
            busy = value;
            captureButton.Enabled = !value && languages.SelectedIndex >= 0;
            trayCapture.Enabled = captureButton.Enabled;
            languages.Enabled = !value && languages.Items.Count > 0;
            copyButton.Enabled = !value && result.TextLength > 0;
        }

        private void SetStatus(string message, bool notify)
        {
            status.Text = message;
            if (notify)
                tray.ShowBalloonTip(2200, Text, message, ToolTipIcon.None);
        }

        private void OpenWindow()
        {
            Show();
            if (WindowState == FormWindowState.Minimized)
                WindowState = FormWindowState.Normal;
            Activate();
        }

        private static string ErrorCode(Exception ex)
        {
            return "0x" + ex.HResult.ToString("X8");
        }

        private static Label LabelFor(string text, Color color)
        {
            return new Label { Text = text, AutoSize = true, ForeColor = color, Margin = Padding.Empty };
        }

        private static Button ButtonFor(string text, bool primary)
        {
            var button = new Button
            {
                Text = text,
                AutoSize = true,
                MinimumSize = new Size(115, 36),
                Dock = DockStyle.Fill,
                FlatStyle = FlatStyle.Flat,
                UseVisualStyleBackColor = false,
                BackColor = primary ? Accent : Color.White,
                ForeColor = primary ? Color.White : Ink,
                Margin = Padding.Empty
            };
            button.FlatAppearance.BorderColor = primary ? Accent : Color.FromArgb(168, 183, 210);
            return button;
        }

        [DllImport("user32.dll", SetLastError = true)]
        private static extern bool RegisterHotKey(IntPtr window, int id, uint modifiers, uint key);

        [DllImport("user32.dll", SetLastError = true)]
        private static extern bool UnregisterHotKey(IntPtr window, int id);
    }
}
