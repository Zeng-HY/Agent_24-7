using System;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Windows.Forms;
using System.Runtime.InteropServices;
using Microsoft.Win32;

namespace AgentRemoteChrome {
    // Run on the owner form's STA thread. Folder selection returns one directory
    // path, never a recursive list of its files.
    public static class AttachmentPicker {
        [ComImport, Guid("DC1C5A9C-E88A-4DDE-A5A1-60F82A20AEF7")]
        class FileOpenDialog { }

        [ComImport, Guid("43826D1E-E718-42EE-BC55-A1E261C37BFE"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
        interface IShellItem {
            void BindToHandler();
            void GetParent();
            void GetDisplayName(uint sigdn, [MarshalAs(UnmanagedType.LPWStr)] out string path);
        }

        [ComImport, Guid("42F85136-DB7E-439C-85F1-E4075D135FC8"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
        interface IFileDialog {
            [PreserveSig] int Show(IntPtr owner);
            void SetFileTypes();
            void SetFileTypeIndex();
            void GetFileTypeIndex();
            void Advise();
            void Unadvise();
            void SetOptions(uint flags);
            void GetOptions(out uint flags);
            void SetDefaultFolder(IShellItem folder);
            void SetFolder(IShellItem folder);
            void GetFolder();
            void GetCurrentSelection();
            void SetFileName();
            void GetFileName();
            void SetTitle([MarshalAs(UnmanagedType.LPWStr)] string title);
            void SetOkButtonLabel([MarshalAs(UnmanagedType.LPWStr)] string label);
            void SetFileNameLabel();
            void GetResult(out IShellItem result);
        }

        [DllImport("shell32.dll", CharSet=CharSet.Unicode, ExactSpelling=true, PreserveSig=false)]
        static extern void SHCreateItemFromParsingName(string path, IntPtr context, ref Guid iid, out IShellItem item);

        public static string[] Choose(Form owner, bool folder, string directory) {
            if (owner == null || owner.IsDisposed || owner.InvokeRequired)
                throw new InvalidOperationException("File picker requires its owner window.");
            if (!folder) {
                using (var dlg = new OpenFileDialog()) {
                    dlg.AutoUpgradeEnabled = true;
                    dlg.Title = "添加文件";
                    dlg.Filter = "所有文件 (*.*)|*.*";
                    dlg.Multiselect = true;
                    dlg.CheckFileExists = true;
                    dlg.RestoreDirectory = true;
                    if (!String.IsNullOrEmpty(directory)) dlg.InitialDirectory = directory;
                    return dlg.ShowDialog(owner) == DialogResult.OK ? dlg.FileNames : new string[0];
                }
            }
            const uint PickFolders=0x20, ForceFileSystem=0x40, NoChangeDir=0x08, PathMustExist=0x800;
            const int Cancelled=unchecked((int)0x800704C7);
            IFileDialog dialog = (IFileDialog)new FileOpenDialog();
            IShellItem start=null, result=null;
            try {
                uint flags;
                dialog.GetOptions(out flags);
                dialog.SetOptions(flags | PickFolders | ForceFileSystem | NoChangeDir | PathMustExist);
                dialog.SetTitle("添加文件夹");
                dialog.SetOkButtonLabel("选择文件夹");
                if (!String.IsNullOrEmpty(directory)) {
                    Guid iid=typeof(IShellItem).GUID;
                    try {
                        SHCreateItemFromParsingName(directory, IntPtr.Zero, ref iid, out start);
                        dialog.SetFolder(start);
                    } catch (COMException) { /* A project can have moved since the conversation. */ }
                }
                int hr=dialog.Show(owner.Handle);
                if (hr==Cancelled) return new string[0];
                Marshal.ThrowExceptionForHR(hr);
                dialog.GetResult(out result);
                string path;
                result.GetDisplayName(0x80058000, out path); // SIGDN_FILESYSPATH
                return new[] {path};
            } finally {
                if (result!=null) Marshal.ReleaseComObject(result);
                if (start!=null) Marshal.ReleaseComObject(start);
                Marshal.ReleaseComObject(dialog);
            }
        }
    }

    // Keep standard WS_THICKFRAME/WS_CAPTION behaviors (Aero Snap, shadows, Win11 rounded corners,
    // minimize animation) while handing the title bar area to the bundled local WebView2.
    public sealed class FramelessHost : NativeWindow, IDisposable {
        const int WM_NCCALCSIZE = 0x0083;
        const int WM_NCLBUTTONDOWN = 0x00A1;
        const int WM_SETTINGCHANGE = 0x001A;
        const int WM_DPICHANGED = 0x02E0;
        const int WM_SYSCOMMAND = 0x0112;
        const int WM_NCACTIVATE = 0x0086;

        const int HTCAPTION = 2;
        const int HTTOP = 12;
        const int HTTOPLEFT = 13;
        const int HTTOPRIGHT = 14;

        const int SM_CXFRAME = 32;
        const int SM_CYFRAME = 33;
        const int SM_CXPADDEDBORDER = 92;

        const uint SWP_NOSIZE = 0x0001;
        const uint SWP_NOMOVE = 0x0002;
        const uint SWP_NOZORDER = 0x0004;
        const uint SWP_NOACTIVATE = 0x0010;
        const uint SWP_FRAMECHANGED = 0x0020;

        const uint MONITOR_DEFAULTTONEAREST = 0x00000002;
        const uint TPM_RETURNCMD = 0x0100;
        const uint TPM_RIGHTBUTTON = 0x0002;
        const uint MF_BYCOMMAND = 0x0000;
        const uint MF_ENABLED = 0x0000;
        const uint MF_GRAYED = 0x0001;

        const uint SC_RESTORE = 0xF120;
        const uint SC_MOVE = 0xF010;
        const uint SC_SIZE = 0xF000;
        const uint SC_MINIMIZE = 0xF020;
        const uint SC_MAXIMIZE = 0xF030;

        const int DWMWA_USE_IMMERSIVE_DARK_MODE_BEFORE_20H1 = 19;
        const int DWMWA_USE_IMMERSIVE_DARK_MODE = 20;
        const int DWMWA_WINDOW_CORNER_PREFERENCE = 33;
        const int DWMWA_BORDER_COLOR = 34;
        const int DWMWCP_ROUND = 2;

        [StructLayout(LayoutKind.Sequential)]
        struct RECT {
            public int Left;
            public int Top;
            public int Right;
            public int Bottom;
        }

        [StructLayout(LayoutKind.Sequential)]
        struct NCCALCSIZE_PARAMS {
            public RECT rgrc0;
            public RECT rgrc1;
            public RECT rgrc2;
            public IntPtr lppos;
        }

        [StructLayout(LayoutKind.Sequential)]
        struct MARGINS {
            public int cxLeftWidth;
            public int cxRightWidth;
            public int cyTopHeight;
            public int cyBottomHeight;
        }

        [StructLayout(LayoutKind.Sequential)]
        struct MONITORINFO {
            public int cbSize;
            public RECT rcMonitor;
            public RECT rcWork;
            public uint dwFlags;
        }

        [DllImport("user32.dll")] static extern bool IsZoomed(IntPtr hwnd);
        [DllImport("user32.dll")] static extern bool ReleaseCapture();
        [DllImport("user32.dll")] static extern IntPtr SendMessage(IntPtr hwnd, int msg, IntPtr wParam, IntPtr lParam);
        [DllImport("user32.dll")] static extern bool PostMessage(IntPtr hwnd, int msg, IntPtr wParam, IntPtr lParam);
        [DllImport("user32.dll")] static extern bool SetWindowPos(IntPtr hwnd, IntPtr after, int x, int y, int cx, int cy, uint flags);
        [DllImport("user32.dll")] static extern int GetSystemMetrics(int index);
        [DllImport("user32.dll")] static extern int GetSystemMetricsForDpi(int index, uint dpi);
        [DllImport("user32.dll")] static extern uint GetDpiForWindow(IntPtr hwnd);
        [DllImport("user32.dll")] static extern uint GetDoubleClickTime();
        [DllImport("user32.dll")] static extern IntPtr MonitorFromWindow(IntPtr hwnd, uint flags);
        [DllImport("user32.dll")] static extern bool GetMonitorInfo(IntPtr monitor, ref MONITORINFO info);
        [DllImport("user32.dll")] static extern IntPtr GetSystemMenu(IntPtr hwnd, bool revert);
        [DllImport("user32.dll")] static extern bool EnableMenuItem(IntPtr menu, uint item, uint enable);
        [DllImport("user32.dll")] static extern uint TrackPopupMenu(IntPtr menu, uint flags, int x, int y, int reserved, IntPtr hwnd, IntPtr rect);
        [DllImport("dwmapi.dll")] static extern int DwmExtendFrameIntoClientArea(IntPtr hwnd, ref MARGINS margins);
        [DllImport("dwmapi.dll")] static extern int DwmSetWindowAttribute(IntPtr hwnd, int attr, ref int value, int size);

        readonly Form form;
        readonly Action<bool> onThemeChanged;
        readonly Action<int> onDpiChanged;
        readonly Action<bool> onMaximizedChanged;
        bool lastDark;
        bool? selectedDark;
        bool lastMaximized;
        int lastDragTick;
        Point lastDragPoint;
        bool disposed;

        public FramelessHost(Form form, Action<bool> onThemeChanged, Action<int> onDpiChanged, Action<bool> onMaximizedChanged) {
            this.form = form;
            this.onThemeChanged = onThemeChanged;
            this.onDpiChanged = onDpiChanged;
            this.onMaximizedChanged = onMaximizedChanged;
            this.lastDark = IsDarkMode();
            this.lastMaximized = form.WindowState == FormWindowState.Maximized;
            form.HandleCreated += OnHandleCreated;
            form.HandleDestroyed += OnHandleDestroyed;
            form.SizeChanged += OnSizeChanged;
            if (form.IsHandleCreated) {
                Attach(form.Handle);
            }
        }

        public static bool IsDarkMode() {
            try {
                using (var key = Registry.CurrentUser.OpenSubKey(@"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize")) {
                    if (key != null) {
                        object val = key.GetValue("AppsUseLightTheme");
                        if (val is int) return ((int)val) == 0;
                    }
                }
            } catch { }
            return false;
        }

        public int CurrentDpi() {
            if (!form.IsHandleCreated) return 96;
            try {
                uint dpi = GetDpiForWindow(form.Handle);
                if (dpi >= 72 && dpi <= 480) return (int)dpi;
            } catch { }
            try {
                using (var g = form.CreateGraphics()) {
                    return (int)Math.Round(g.DpiX);
                }
            } catch {
                return 96;
            }
        }

        void Attach(IntPtr hwnd) {
            if (hwnd == IntPtr.Zero) return;
            if (Handle != hwnd) {
                if (Handle != IntPtr.Zero) ReleaseHandle();
                AssignHandle(hwnd);
            }
            ApplyFrameAndTheme(hwnd);
            SetWindowPos(hwnd, IntPtr.Zero, 0, 0, 0, 0,
                SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE | SWP_FRAMECHANGED);
        }

        // An explicit app selection takes precedence over WM_SETTINGCHANGE.
        public void SetAppearance(bool dark) {
            selectedDark = dark;
            ApplyFrameAndTheme(Handle);
        }

        void ApplyFrameAndTheme(IntPtr hwnd) {
            if (hwnd == IntPtr.Zero) return;
            var margins = new MARGINS { cxLeftWidth = 0, cxRightWidth = 0, cyTopHeight = 1, cyBottomHeight = 0 };
            try { DwmExtendFrameIntoClientArea(hwnd, ref margins); } catch { }
            int dark = (selectedDark ?? IsDarkMode()) ? 1 : 0;
            try {
                if (DwmSetWindowAttribute(hwnd, DWMWA_USE_IMMERSIVE_DARK_MODE, ref dark, sizeof(int)) != 0) {
                    DwmSetWindowAttribute(hwnd, DWMWA_USE_IMMERSIVE_DARK_MODE_BEFORE_20H1, ref dark, sizeof(int));
                }
            } catch { }
            try {
                int corner = DWMWCP_ROUND;
                DwmSetWindowAttribute(hwnd, DWMWA_WINDOW_CORNER_PREFERENCE, ref corner, sizeof(int));
            } catch { }
            try {
                // COLORREF is 0x00BBGGRR. Match the workbench dividers.
                int border = dark == 1 ? 0x00323434 : 0x00DDE3E5;
                DwmSetWindowAttribute(hwnd, DWMWA_BORDER_COLOR, ref border, sizeof(int));
            } catch { }
            Color bg = dark == 1 ? Color.FromArgb(31, 31, 30) : Color.FromArgb(255, 255, 255);
            if (form.BackColor != bg) form.BackColor = bg;
        }

        void OnHandleCreated(object sender, EventArgs e) {
            Attach(form.Handle);
        }

        void OnHandleDestroyed(object sender, EventArgs e) {
            if (Handle != IntPtr.Zero) ReleaseHandle();
        }

        void OnSizeChanged(object sender, EventArgs e) {
            bool max = form.WindowState == FormWindowState.Maximized;
            if (max != lastMaximized) {
                lastMaximized = max;
                if (onMaximizedChanged != null) onMaximizedChanged(max);
            }
        }

        int MetricForDpi(int index, uint dpi) {
            try {
                return GetSystemMetricsForDpi(index, dpi);
            } catch {
                return (int)Math.Round(GetSystemMetrics(index) * (dpi / 96.0));
            }
        }

        protected override void WndProc(ref Message m) {
            if (m.Msg == WM_NCCALCSIZE && m.WParam != IntPtr.Zero) {
                var calc = (NCCALCSIZE_PARAMS)Marshal.PtrToStructure(m.LParam, typeof(NCCALCSIZE_PARAMS));
                if (IsZoomed(m.HWnd)) {
                    IntPtr mon = MonitorFromWindow(m.HWnd, MONITOR_DEFAULTTONEAREST);
                    var mi = new MONITORINFO();
                    mi.cbSize = Marshal.SizeOf(typeof(MONITORINFO));
                    if (mon != IntPtr.Zero && GetMonitorInfo(mon, ref mi)) {
                        calc.rgrc0 = mi.rcWork;
                        // Leave 1px when taskbar is auto-hidden so moving to the edge reveals it.
                        if (mi.rcWork.Left == mi.rcMonitor.Left && mi.rcWork.Top == mi.rcMonitor.Top &&
                            mi.rcWork.Right == mi.rcMonitor.Right && mi.rcWork.Bottom == mi.rcMonitor.Bottom) {
                            calc.rgrc0.Bottom -= 1;
                        }
                    } else {
                        uint dpi = (uint)CurrentDpi();
                        int pad = MetricForDpi(SM_CXPADDEDBORDER, dpi);
                        int fx = MetricForDpi(SM_CXFRAME, dpi) + pad;
                        int fy = MetricForDpi(SM_CYFRAME, dpi) + pad;
                        calc.rgrc0.Left += fx;
                        calc.rgrc0.Top += fy;
                        calc.rgrc0.Right -= fx;
                        calc.rgrc0.Bottom -= fy;
                    }
                } else {
                    uint dpi = (uint)CurrentDpi();
                    int pad = MetricForDpi(SM_CXPADDEDBORDER, dpi);
                    int fx = MetricForDpi(SM_CXFRAME, dpi) + pad;
                    int fy = MetricForDpi(SM_CYFRAME, dpi) + pad;
                    calc.rgrc0.Left += fx;
                    calc.rgrc0.Right -= fx;
                    calc.rgrc0.Bottom -= fy;
                }
                Marshal.StructureToPtr(calc, m.LParam, false);
                m.Result = IntPtr.Zero;
                return;
            }
            if (m.Msg == WM_NCACTIVATE) {
                // Prevent Windows from repainting the removed standard title bar when focus changes.
                m.Result = new IntPtr(1);
                return;
            }
            if (m.Msg == WM_SETTINGCHANGE) {
                base.WndProc(ref m);
                bool dark = IsDarkMode();
                if (dark != lastDark) {
                    lastDark = dark;
                    ApplyFrameAndTheme(m.HWnd);
                    if (onThemeChanged != null) onThemeChanged(dark);
                }
                return;
            }
            if (m.Msg == WM_DPICHANGED) {
                // WinForms may already resize the form. Use the absolute suggested
                // bounds only if needed and leave maximized placement to Windows.
                int dpi = (int)(m.WParam.ToInt64() & 0xFFFF);
                RECT next = m.LParam != IntPtr.Zero
                    ? (RECT)Marshal.PtrToStructure(m.LParam, typeof(RECT)) : new RECT();
                base.WndProc(ref m);
                if (dpi >= 72 && dpi <= 480 && !disposed && !form.IsDisposed) {
                    if (onDpiChanged != null) onDpiChanged(dpi);
                    Rectangle target = Rectangle.FromLTRB(next.Left, next.Top, next.Right, next.Bottom);
                    if (form.WindowState == FormWindowState.Normal && target.Width > 0 &&
                        target.Height > 0 && form.Bounds != target) {
                        SetWindowPos(m.HWnd, IntPtr.Zero, target.X, target.Y, target.Width, target.Height,
                                     SWP_NOZORDER | SWP_NOACTIVATE);
                    }
                }
                return;
            }
            base.WndProc(ref m);
        }

        public void BeginDrag() {
            if (disposed || !form.IsHandleCreated) return;
            int now = Environment.TickCount;
            Point pos = Cursor.Position;
            int dt = unchecked(now - lastDragTick);
            if (dt >= 0 && dt <= (int)GetDoubleClickTime() &&
                Math.Abs(pos.X - lastDragPoint.X) <= 4 && Math.Abs(pos.Y - lastDragPoint.Y) <= 4) {
                lastDragTick = 0;
                ToggleMaximize();
                return;
            }
            lastDragTick = now;
            lastDragPoint = pos;
            ReleaseCapture();
            SendMessage(form.Handle, WM_NCLBUTTONDOWN, new IntPtr(HTCAPTION), IntPtr.Zero);
        }

        public void BeginResize(int hitTest) {
            if (disposed || !form.IsHandleCreated || form.WindowState == FormWindowState.Maximized) return;
            if (hitTest != HTTOP && hitTest != HTTOPLEFT && hitTest != HTTOPRIGHT) return;
            ReleaseCapture();
            SendMessage(form.Handle, WM_NCLBUTTONDOWN, new IntPtr(hitTest), IntPtr.Zero);
        }

        public void Minimize() {
            if (disposed || form.IsDisposed) return;
            form.WindowState = FormWindowState.Minimized;
        }

        public void ToggleMaximize() {
            if (disposed || form.IsDisposed) return;
            form.WindowState = form.WindowState == FormWindowState.Maximized
                ? FormWindowState.Normal
                : FormWindowState.Maximized;
        }

        public void ShowSystemMenu() {
            if (disposed || !form.IsHandleCreated) return;
            IntPtr menu = GetSystemMenu(form.Handle, false);
            if (menu == IntPtr.Zero) return;
            bool max = form.WindowState == FormWindowState.Maximized;
            EnableMenuItem(menu, SC_RESTORE, MF_BYCOMMAND | (max ? MF_ENABLED : MF_GRAYED));
            EnableMenuItem(menu, SC_MOVE, MF_BYCOMMAND | (max ? MF_GRAYED : MF_ENABLED));
            EnableMenuItem(menu, SC_SIZE, MF_BYCOMMAND | (max ? MF_GRAYED : MF_ENABLED));
            EnableMenuItem(menu, SC_MINIMIZE, MF_BYCOMMAND | MF_ENABLED);
            EnableMenuItem(menu, SC_MAXIMIZE, MF_BYCOMMAND | (max ? MF_GRAYED : MF_ENABLED));
            Point pos = Cursor.Position;
            uint cmd = TrackPopupMenu(menu, TPM_RETURNCMD | TPM_RIGHTBUTTON, pos.X, pos.Y, 0, form.Handle, IntPtr.Zero);
            if (cmd != 0) {
                PostMessage(form.Handle, WM_SYSCOMMAND, new IntPtr(cmd), IntPtr.Zero);
            }
        }

        public void Dispose() {
            if (disposed) return;
            disposed = true;
            form.HandleCreated -= OnHandleCreated;
            form.HandleDestroyed -= OnHandleDestroyed;
            form.SizeChanged -= OnSizeChanged;
            if (Handle != IntPtr.Zero) ReleaseHandle();
        }
    }

}
