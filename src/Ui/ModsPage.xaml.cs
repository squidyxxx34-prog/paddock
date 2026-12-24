using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;

namespace Paddock {
    /// <summary>One line of the library, as it stands on this PC.</summary>
    public sealed class ModRow : INotifyPropertyChanged {
        public readonly Mod Mod;
        public ModRow(Mod m) { Mod = m; }
        public string Name { get { return Mod.Name; } }
        public string Info { get { return Mod.Info; } }
        public bool Installed, Playable_ = true;
        public string Error;
        public int Place = -1;         // in the queue: 0 is being installed
        public double Done { get; private set; }
        public bool Queued { get { return Place >= 0; } }
        public bool Failed { get { return Error != null; } }
        public bool Playable { get { return Playable_; } }
        public bool CanInstall { get { return !Installed && !Queued; } }
        public bool CanRemove { get { return Installed && !Queued; } }
        public bool CanUse { get { return CanRemove && Mod.Use != null; } }
        public string Step { get { return Place > 0 ? "En attente" : Done < 0.995 ? "Téléchargement " + (Done * 100).ToString("0") + " %" : "Installation…"; } }
        public string Under {
            get {
                if (Error != null) return Error;
                var mb = Mod.Size / 1e6;
                return Mod.By + " · " + (Playable_ ? mb < 1 ? "moins de 1 Mo" : mb.ToString("0") + " Mo" : "il te manque la voiture du jeu qui sert de base (DLC)");
            }
        }
        public event PropertyChangedEventHandler PropertyChanged;
        public void Tell() { PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(null)); }
        public void Progress(double d) {
            if (d < 1 && Math.Abs(d - Done) < 0.01) return;
            Done = d;
            PropertyChanged?.Invoke(this, new PropertyChangedEventArgs("Done"));
            PropertyChanged?.Invoke(this, new PropertyChangedEventArgs("Step"));
        }
    }

    public partial class ModsPage : UserControl, IPage {
        static readonly string[] Names = { "Voitures", "Circuits", "Manette", "Image", "Apps" };
        List<ModRow> rows = new List<ModRow>();
        readonly List<ModRow> queue = new List<ModRow>();
        string cat = "Voitures";
        bool working, watching;
        DateTime until = DateTime.MinValue;
        readonly HashSet<string> seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);

        public ModsPage() {
            InitializeComponent();
            foreach (var n in Names) {
                var name = n;
                var b = new RadioButton { Style = (Style)FindResource("Choice"), GroupName = "cat", Content = n, IsChecked = n == cat };
                b.Checked += (s, e) => { cat = name; Filter(); Scroll.ScrollToTop(); };
                Cats.Children.Add(b);
            }
        }
        public void Shown() { Refresh(); }

        public void Refresh() {
            var E = Engine.I;
            if (rows.Count == 0 && E.Catalog.Mods.Count > 0) rows = E.Catalog.Mods.Select(m => new ModRow(m)).ToList();
            foreach (var r in rows) {
                r.Installed = Library.Installed(r.Mod.Id, E.Store);
                r.Playable_ = E.Ac == null || Library.Donor(r.Mod, E.Ac);
                r.Tell();
            }
            Filter();
        }

        void Filter() {
            var q = Search.Text.Trim();
            Func<string, bool> has = s => CultureInfo.CurrentCulture.CompareInfo.IndexOf(s ?? "", q, CompareOptions.IgnoreCase | CompareOptions.IgnoreNonSpace) >= 0;
            Func<string, string, string, string, bool> fits = (c, a, b, d) => q == "" ? c == cat : has(a) || has(b) || has(d);   // a search goes through every category
            var l = rows.Where(r => fits(r.Mod.Cat, r.Name, r.Mod.By, r.Info)).OrderBy(r => r.Playable_ ? 0 : 1).ToList();
            var p = Engine.I.Catalog.Pages.Where(x => fits(x.Cat, x.Name, x.By, x.Info)).ToList();
            Cats.IsEnabled = q == ""; Cats.Opacity = q == "" ? 1 : 0.45;
            Clicks.ItemsSource = l;
            Pages.ItemsSource = p;
            ClickTitle.Visibility = l.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
            PageHead.Visibility = p.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
            Nothing.Visibility = l.Count + p.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
            Nothing.Text = q == "" ? "Rien ici pour l'instant." : "Aucun mod ne correspond à « " + q + " ».";
        }
        void OnSearch(object s, TextChangedEventArgs e) { Filter(); }

        async void OnInstall(object s, RoutedEventArgs e) {
            var r = (ModRow)((Button)s).Tag;
            if (r.Queued || !Engine.I.Need()) return;
            r.Error = null; r.Progress(0);
            queue.Add(r);
            Line();
            if (working) return;
            working = true;
            while (queue.Count > 0) { await Install(queue[0]); queue.RemoveAt(0); Line(); }
            working = false;
            Refresh();
        }
        void Line() {
            foreach (var r in rows.Where(x => x.Queued && !queue.Contains(x))) { r.Place = -1; r.Tell(); }
            for (var i = 0; i < queue.Count; i++) { queue[i].Place = i; queue[i].Tell(); }
        }

        async Task Install(ModRow r) {
            var E = Engine.I;
            var m = r.Mod;
            try {
                var on = false;
                await Task.Run(async () => {
                    await Library.Install(m, E.Ac, E.Store, (x, dir) => Library.Fetch(x, dir, d => Dispatcher.BeginInvoke(new Action(() => r.Progress(d)))));
                    var cfg = Game.Cfg();
                    if (m.Cat == "Manette" && m.Use != null && cfg != null) { Library.Enable(m.Use, cfg); on = true; }
                });
                r.Installed = true;
                E.Say(m.Name + " est installé." + (m.Cat == "Voitures" || m.Cat == "Circuits" ? " S'il n'apparaît pas dans Content Manager, ferme-le et rouvre-le." : m.Cat == "Apps" ? " En course, il est dans la barre d'apps à droite de l'écran."
                    : m.Cat == "Image" ? " Clique sur Activer pour t'en servir." : on ? " Il est activé pour ta prochaine course." : ""));
            } catch (Exception e) when (e is Failure || e is IOException || e is UnauthorizedAccessException) {
                r.Error = e is Failure ? e.Message : "Un fichier est bloqué : ferme le jeu et Content Manager, puis réessaie.";
                E.Log(e.ToString());
                E.Say(m.Name + " : " + r.Error, true);
            }
        }

        async void OnRemove(object s, RoutedEventArgs e) {
            var m = ((ModRow)((Button)s).Tag).Mod;
            if (working) { Engine.I.Say("Attends la fin de l'installation en cours.", true); return; }
            var E = Engine.I;
            if (await E.Do(() => {
                var cfg = Game.Cfg();
                if (m.Use != null && cfg != null) Library.Disable(m.Use, cfg);
                Library.Remove(m.Id, E.Ac, E.Store);
            })) E.Say(m.Name + " est retiré.");
            Refresh();
        }
        async void OnUse(object s, RoutedEventArgs e) {
            var m = ((ModRow)((Button)s).Tag).Mod;
            if (await Engine.I.Do(() => Library.Enable(m.Use, Game.CfgOrFail()))) Engine.I.Say(m.Name + " est activé pour ta prochaine course." + (m.Cat == "Image" ? " Pour revenir à Kaze : page Image, puis ton niveau." : ""));
            Engine.I.Tell();
        }

        // Mods kept on their author's page: Paddock waits for the archive to land in Downloads ------------------

        IEnumerable<string> Archives() { return Disk.Names(Game.Downloads()).Where(n => new[] { ".zip", ".7z", ".rar" }.Contains(Path.GetExtension(n).ToLowerInvariant())); }

        async void OnVisit(object s, RoutedEventArgs e) {
            var p = (Page)((Button)s).Tag;
            string url = p.Url, name = p.Name;
            if (!url.StartsWith("https://")) return;
            Process.Start(new ProcessStartInfo(url) { UseShellExecute = true });
            Engine.I.Say("Télécharge " + name + " sur la page qui vient de s'ouvrir. Dès qu'il est dans Téléchargements, je le passe à Content Manager.");
            if (!watching) { seen.Clear(); foreach (var a in Archives()) seen.Add(a); }
            until = DateTime.Now.AddHours(1);
            if (watching) return;
            watching = true;
            var sizes = new Dictionary<string, long>(StringComparer.OrdinalIgnoreCase);
            while (DateTime.Now < until) {
                await Task.Delay(3000);
                foreach (var a in Archives().Where(x => !seen.Contains(x)).ToList()) {
                    var f = Path.Combine(Game.Downloads(), a);
                    long size;
                    try { size = new FileInfo(f).Length; } catch (IOException) { continue; }
                    long was;
                    if (size == 0 || !sizes.TryGetValue(a, out was) || was != size) { sizes[a] = size; continue; }   // still being written
                    seen.Add(a);
                    var list = await Task.Run(() => { try { return Library.Contents(f); } catch (IOException) { return ""; } });
                    if (list != null && !Library.LooksLikeMod(list)) continue;   // null: can't be read here, Content Manager will tell
                    ((MainWindow)Application.Current.MainWindow ?? (MainWindow)Window.GetWindow(this)).Take(new[] { f });
                }
            }
            watching = false;
        }
    }
}
