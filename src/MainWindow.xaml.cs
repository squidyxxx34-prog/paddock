using System;
using System.ComponentModel;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Threading;
using Forms = System.Windows.Forms;

namespace Paddock {
    public partial class MainWindow : Window {
        readonly HomePage home = new HomePage();
        readonly GaragePage garage = new GaragePage();
        readonly LookPage look = new LookPage();
        readonly CrashPage crash = new CrashPage();
        readonly ModsPage mods = new ModsPage();
        readonly DispatcherTimer beat = new DispatcherTimer { Interval = TimeSpan.FromSeconds(2) };
        Forms.NotifyIcon tray;
        bool quitting;
        int alone;

        public MainWindow() {
            InitializeComponent();
            Height = Math.Min(Height, SystemParameters.WorkArea.Height);
            Width = Math.Min(Width, SystemParameters.WorkArea.Width);
            foreach (var pair in new[] { new { B = NavHome, P = (UserControl)home }, new { B = NavGarage, P = (UserControl)garage }, new { B = NavLook, P = (UserControl)look }, new { B = NavCrash, P = (UserControl)crash }, new { B = NavMods, P = (UserControl)mods } }) {
                var x = pair;
                x.B.Checked += (s, e) => { Host.Content = x.P; (x.P as IPage)?.Shown(); };
            }
            Host.Content = home;
            home.Go += where => { (where == "garage" ? NavGarage : where == "image" ? NavLook : where == "crashs" ? NavCrash : NavMods).IsChecked = true; };
            Engine.I.Said += (text, bad) => { BarText.Text = text; BarDot.Fill = (Brush)FindResource(bad ? "Bad" : "Good"); Bar.Visibility = Visibility.Visible; };
            Engine.I.Changed += () => { foreach (var p in new IPage[] { home, garage, look, crash, mods }) p.Refresh(); Beat(); };
            PreviewDragEnter += (s, e) => { if (Files(e) != null) Veil.Visibility = Visibility.Visible; };
            PreviewDragOver += (s, e) => { e.Effects = Files(e) != null ? DragDropEffects.Copy : DragDropEffects.None; e.Handled = true; };
            PreviewDragLeave += (s, e) => { var p = e.GetPosition(this); if (p.X <= 1 || p.Y <= 1 || p.X >= ActualWidth - 1 || p.Y >= ActualHeight - 1) Veil.Visibility = Visibility.Collapsed; };
            PreviewDrop += (s, e) => { Veil.Visibility = Visibility.Collapsed; var f = Files(e); e.Handled = true; if (f != null) Take(f); };
            beat.Tick += (s, e) => Beat();
        }

        static string[] Files(DragEventArgs e) {
            if (e.Data.GetDataPresent(DataFormats.FileDrop)) return e.Data.GetData(DataFormats.FileDrop) as string[];
            var t = e.Data.GetDataPresent(DataFormats.UnicodeText) ? e.Data.GetData(DataFormats.UnicodeText) as string : null;
            return t != null && t.StartsWith("acmanager:", StringComparison.OrdinalIgnoreCase) ? new[] { t.Trim() } : null;
        }

        public async void Begin(string[] args) {
            beat.Start(); Beat();
            await Engine.I.Look();
            if (args.Length > 0) Take(args);
            else if (Engine.I.Get("auto") == "oui" && Engine.I.Ac != null) await Engine.I.OpenCm();
        }

        /// <summary>Mods and links go to Content Manager, which knows how to install everything.</summary>
        public async void Take(string[] files) {
            var l = files.Where(f => f.StartsWith("acmanager:", StringComparison.OrdinalIgnoreCase) || Disk.Exists(f)).ToArray();
            if (l.Length == 0) return;
            if (!await Engine.I.OpenCm(l)) return;
            var mods = l.Where(f => !f.StartsWith("acmanager:", StringComparison.OrdinalIgnoreCase)).ToArray();
            Engine.I.Say(mods.Length == 0 ? "Lien passé à Content Manager." : (mods.Length == 1 ? "« " + Path.GetFileName(mods[0]) + " » est passé" : mods.Length + " fichiers sont passés") + " à Content Manager. Valide l'installation dans sa fenêtre, avec le menu ☰ en haut à droite.");
        }

        void OnHide(object s, RoutedEventArgs e) { Bar.Visibility = Visibility.Collapsed; }

        void Beat() {
            var E = Engine.I;
            bool race = Game.Racing, cm = Game.CmRunning(E.Cm), lacks = !Parts.Cpp || !Parts.DirectX(E.Ac);
            Now.Text = !E.Looked ? "Je regarde ce qu'il y a sur ce PC…" : race ? "Course en cours" : cm ? "Content Manager est ouvert" : E.Ac == null ? "Jeu introuvable" : lacks ? "Il manque un composant" : "Prêt";
            Lamp.Fill = (Brush)FindResource(race ? "Sun" : cm ? "Good" : !E.Looked ? "Faint" : E.Ac == null ? "Bad" : lacks ? "Warn" : "Good");
            E.Watch();
            E.Recheck();
            // Hidden with nothing left to watch over: time to go
            alone = !IsVisible && !race && !cm ? alone + 1 : 0;
            if (alone > 5) Quit();
        }

        [DllImport("dwmapi.dll")] static extern int DwmSetWindowAttribute(IntPtr window, int what, ref int value, int size);

        /// <summary>A dark title bar, in the window's own colour on Windows 11.</summary>
        protected override void OnSourceInitialized(EventArgs e) {
            base.OnSourceInitialized(e);
            var c = ((SolidColorBrush)FindResource("Rail")).Color;
            int dark = 1, colour = c.R | c.G << 8 | c.B << 16;
            var me = new System.Windows.Interop.WindowInteropHelper(this).Handle;
            try { DwmSetWindowAttribute(me, 20, ref dark, 4); DwmSetWindowAttribute(me, 35, ref colour, 4); }
            catch (Exception x) when (x is DllNotFoundException || x is EntryPointNotFoundException) { }
        }

        protected override void OnClosing(CancelEventArgs e) {
            base.OnClosing(e);
            if (quitting) return;
            if (!Game.Racing && !Game.CmRunning(Engine.I.Cm)) { Leave(); return; }   // nothing to watch over: Paddock goes with its window
            e.Cancel = true;
            if (tray == null) {
                tray = new Forms.NotifyIcon { Text = "Paddock", Icon = System.Drawing.Icon.ExtractAssociatedIcon(System.Reflection.Assembly.GetExecutingAssembly().Location), ContextMenuStrip = new Forms.ContextMenuStrip() };
                tray.ContextMenuStrip.Items.Add("Ouvrir Paddock", null, (s, x) => Back());
                tray.ContextMenuStrip.Items.Add("Quitter", null, (s, x) => Quit());
                tray.DoubleClick += (s, x) => Back();
            }
            Hide();
            tray.Visible = true;
            tray.ShowBalloonTip(4000, "Paddock reste là", "Il active les dégâts sur la conduite. Il partira tout seul quand Content Manager sera fermé.", Forms.ToolTipIcon.None);
        }
        public void Back() {
            if (tray != null) tray.Visible = false;
            Show();
            if (WindowState == WindowState.Minimized) WindowState = WindowState.Normal;
            Activate();
        }
        void Quit() {
            if (quitting) return;
            Leave();
            Close();
        }
        public void Leave() {
            quitting = true;
            beat.Stop();
            if (tray != null) { tray.Visible = false; tray.Dispose(); tray = null; }
        }
        protected override void OnClosed(EventArgs e) {
            base.OnClosed(e);
            Application.Current.Shutdown();
        }
    }

    interface IPage {
        void Refresh();   // something changed
        void Shown();     // the person just came here
    }
}
