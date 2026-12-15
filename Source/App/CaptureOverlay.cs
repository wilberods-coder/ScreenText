using System;
using System.Drawing;
using System.Drawing.Imaging;
using System.Windows.Forms;

namespace ScreenText
{
    internal sealed class CaptureOverlay : Form
    {
        private readonly Bitmap desktop;
        private readonly Point instructionCenter;
        private Point origin;
        private bool dragging;
        private Rectangle selection;

        public CaptureOverlay(Bitmap desktop, Rectangle bounds, Rectangle primaryScreen)
        {
            this.desktop = desktop;
            instructionCenter = new Point(primaryScreen.Left - bounds.Left + primaryScreen.Width / 2,
                primaryScreen.Top - bounds.Top + 32);
            AutoScaleMode = AutoScaleMode.None;
            FormBorderStyle = FormBorderStyle.None;
            StartPosition = FormStartPosition.Manual;
            Bounds = bounds;
            TopMost = true;
            ShowInTaskbar = false;
            Cursor = Cursors.Cross;
            DoubleBuffered = true;
            AccessibleName = "Выбор области экрана";
        }

        public static Bitmap SelectRegion()
        {
            Rectangle bounds = SystemInformation.VirtualScreen;
            using (var desktop = new Bitmap(bounds.Width, bounds.Height, PixelFormat.Format32bppRgb))
            {
                using (var graphics = Graphics.FromImage(desktop))
                    graphics.CopyFromScreen(bounds.Location, Point.Empty, bounds.Size);

                using (var overlay = new CaptureOverlay(desktop, bounds, Screen.PrimaryScreen.Bounds))
                {
                    if (overlay.ShowDialog() != DialogResult.OK)
                        return null;

                    return desktop.Clone(overlay.selection, PixelFormat.Format32bppRgb);
                }
            }
        }

        protected override void OnPaint(PaintEventArgs e)
        {
            e.Graphics.DrawImageUnscaled(desktop, 0, 0);
            using (var shade = new SolidBrush(Color.FromArgb(148, 14, 21, 36)))
                e.Graphics.FillRectangle(shade, ClientRectangle);

            if (!selection.IsEmpty)
            {
                e.Graphics.DrawImage(desktop, selection, selection, GraphicsUnit.Pixel);
                using (var border = new Pen(Color.FromArgb(122, 202, 255), 2))
                    e.Graphics.DrawRectangle(border, selection);
            }

            if (!dragging)
            {
                const string instruction = "Выдели область с текстом   ·   Esc — отмена";
                Size size = TextRenderer.MeasureText(instruction, SystemFonts.MessageBoxFont);
                var label = new Rectangle(instructionCenter.X - size.Width / 2 - 14,
                    instructionCenter.Y, size.Width + 28, size.Height + 16);
                using (var background = new SolidBrush(Color.FromArgb(17, 26, 43)))
                    e.Graphics.FillRectangle(background, label);
                TextRenderer.DrawText(e.Graphics, instruction, SystemFonts.MessageBoxFont, label, Color.White,
                    TextFormatFlags.HorizontalCenter | TextFormatFlags.VerticalCenter);
            }
        }

        protected override void OnMouseDown(MouseEventArgs e)
        {
            base.OnMouseDown(e);
            if (e.Button == MouseButtons.Right)
            {
                DialogResult = DialogResult.Cancel;
                return;
            }

            if (e.Button != MouseButtons.Left)
                return;

            origin = e.Location;
            dragging = true;
            Capture = true;
            Invalidate();
        }

        protected override void OnMouseMove(MouseEventArgs e)
        {
            base.OnMouseMove(e);
            if (!dragging)
                return;

            selection = DragBounds(e.Location);
            Invalidate();
        }

        protected override void OnMouseUp(MouseEventArgs e)
        {
            base.OnMouseUp(e);
            if (!dragging || e.Button != MouseButtons.Left)
                return;

            dragging = false;
            Capture = false;
            selection = DragBounds(e.Location);
            if (selection.Width >= 4 && selection.Height >= 4)
                DialogResult = DialogResult.OK;
            else
            {
                selection = Rectangle.Empty;
                Invalidate();
            }
        }

        protected override bool ProcessCmdKey(ref Message message, Keys keys)
        {
            if (keys == Keys.Escape)
            {
                DialogResult = DialogResult.Cancel;
                return true;
            }

            return base.ProcessCmdKey(ref message, keys);
        }

        private Rectangle DragBounds(Point end)
        {
            return Rectangle.Intersect(ClientRectangle, Rectangle.FromLTRB(
                Math.Min(origin.X, end.X), Math.Min(origin.Y, end.Y),
                Math.Max(origin.X, end.X), Math.Max(origin.Y, end.Y)));
        }
    }
}
