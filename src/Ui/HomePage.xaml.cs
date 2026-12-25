using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Shapes;
using Path = System.IO.Path;

namespace Paddock {
    public partial class HomePage : UserControl, IPage {
        public event Action<string> Go;
        List<Car> cars = new List<Car>();

        public HomePage() { InitializeComponent(); Refresh(); }
        public void Shown() { Refresh(); }

        void Row(string what, string state, string tone, string action, RoutedEventHandler click) {
            var g = new Grid { MinHeight = 45 };
            g.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(212) });
            g.ColumnDefinitions.Add(new ColumnDefinition());
            g.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            var name = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
            name.Children.Add(new Ellipse { Width = 9, Height = 9, Fill = (Brush)FindResource(tone), Margin = new Thickness(0, 1, 12, 0), VerticalAlignment = VerticalAlignment.Center });
            name.Children.Add(new TextBlock { Text = what });
            g.Children.Add(name);
            var t = new TextBlock { Text = state, Foreground = (Brush)FindResource("Dim"), TextTrimming = TextTrimming.CharacterEllipsis, VerticalAlignment = VerticalAlignment.Center, ToolTip = state.Length > 60 ? state : null };
            Grid.SetColumn(t, 1); g.Children.Add(t);
            if (action != null) {
                var b = new Button { Content = action, Padding = new Thickness(13, 6, 13, 6), FontSize = 13, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(16, 0, 0, 0) };
                b.Click += click;
                Grid.SetColumn(b, 2); g.Children.Add(b);
            }
            Rows.Children.Add(new Border { BorderBrush = (Brush)FindResource("Line"), BorderThickness = new Thickness(0, Rows.Children.Count == 0 ? 0 : 1, 0, 0), Child = g });
        }

        public void Refresh() {
            var E = Engine.I;
            if (E == null) return;
            Auto.IsChecked = E.Get("auto") == "oui";
            Settle.Visibility = Game.Settled ? Visibility.Collapsed : Visibility.Visible;
            Rows.Children.Clear();
            if (!E.Looked) { Row("Assetto Corsa", "Recherche…", "Faint", null, null); Row("Content Manager", "Recherche…", "Faint", null, null); TownText.Text = "Recherche…"; return; }

            var cfg = Game.Cfg();
            bool csp = E.Csp != null, old = csp && E.Csp.Build < Game.CspBuild, cpp = Parts.Cpp, directx = Parts.DirectX(E.Ac);
            Open.IsEnabled = E.Ac != null;
            Open.Content = E.Cm == null ? "Télécharger et ouvrir Content Manager" : "Ouvrir Content Manager";
            Title.Text = E.Ac == null ? "Où est Assetto Corsa ?" : !cpp ? "Il manque Visual C++" : !directx ? "Il manque DirectX" : !csp ? "Il manque Custom Shaders Patch" : old ? "Custom Shaders Patch est à mettre à jour" : "Prêt à rouler";
            Sub.Text = E.Ac == null ? "Je ne le trouve pas dans tes bibliothèques Steam. Installe-le depuis Steam, ou montre-moi son dossier."
                : !cpp ? "Sans lui, Content Manager s'arrête sur une erreur SlimDX. Clique sur Installer ci-dessous, puis réponds Oui quand Windows demande l'autorisation."
                : !directx ? "Steam l'installe au premier lancement du jeu. Clique sur Lancer depuis Steam ci-dessous, puis ferme le jeu quand il s'affiche."
                : !csp ? "Kaze, les crashs et le HUD en ont besoin. Clique sur Installer ci-dessous, Content Manager fait le reste."
                : old ? "Kaze, les crashs et le HUD ont été réglés sur la " + Game.CspName + "."
                : "Lance tes courses depuis Content Manager et laisse Paddock ouvert, même réduit.";

            Row("Assetto Corsa", E.Ac ?? "Introuvable", E.Ac != null ? "Good" : "Bad", E.Ac != null ? null : "Choisir son dossier", OnFolder);
            if (!cpp) Row("Visual C++ 32 bits", "Absent, Content Manager ne peut pas démarrer", "Bad", "Installer", OnCpp);
            if (E.Ac != null && !directx) Row("DirectX", "Absent, le jeu ne peut pas démarrer", "Bad", "Lancer depuis Steam", async (s, e) => await E.FromSteam());
            Row("Content Manager", E.Cm ?? "Pas sur ce PC, je peux le télécharger", E.Cm != null ? "Good" : "Warn", E.Cm != null ? null : "Je l'ai déjà", OnCm);
            if (E.Ac != null) {
                Row("Custom Shaders Patch", !csp ? "Absent" : "Version " + E.Csp.Name + (old ? ", trop ancienne" : E.Csp.Build > Game.CspBuild ? ", plus récente que celle de ton Mac (" + Game.CspName + ")" : ", la même que sur ton Mac"),
                    !csp ? "Bad" : old ? "Warn" : "Good", !csp ? "Installer la " + Game.CspName : old ? "Passer à la " + Game.CspName : null, OnCsp);
                Kaze.Level l;
                var on = Kaze.Active(cfg);
                Row("Kaze, l'image", on ? "Activé, niveau " + (Enum.TryParse(E.Get("kaze"), out l) ? Kaze.Names[l] : "personnalisé") : "Pas activé" + (cfg == null ? "" : ", tu es sur « " + (Ini.At(cfg, "extension/weather_fx.ini", "BASIC", "IMPLEMENTATION") ?? "base") + " »"),
                    on ? "Good" : "Faint", on ? "Changer" : "Choisir un niveau", (s, e) => Go("image"));
                var crash = GameApp.Crash.Installed(E.Ac);
                Row("Crashs", !crash ? "Coupés" : GameApp.Crash.Get(E.Ac, "PHYS") == "0" ? "Activés, sans effet sur la conduite" : "Activés, avec dégâts sur la conduite en solo", crash ? "Good" : "Faint", "Régler", (s, e) => Go("crashs"));
                var hud = GameApp.Hud.Installed(E.Ac) && GameApp.Hud.Get(E.Ac, "ON") != "0";
                Row("HUD", hud ? "Activé" : "Coupé", hud ? "Good" : "Faint", "Régler", (s, e) => Go("crashs"));
            }

            var town = E.Ac != null && Game.Track(E.Ac, "montarnaud") != null;
            TownGo.Visibility = town ? Visibility.Visible : Visibility.Collapsed;
            TownText.Text = town ? "Une heure de roulage libre, seul, en fin d'après-midi."
                : "Pas encore sur ce PC. Copie « Montarnaud 1-1.zip » (338 Mo) depuis les Téléchargements de ton Mac, puis glisse-le dans cette fenêtre.";
            if (town && cars.Count == 0) {
                cars = Garage.List(E.Ac);
                var pick = cars.Where(c => c.State == CarState.Tuned).OrderByDescending(c => Disk.Date(Path.Combine(c.Folder, Garage.Marker))).FirstOrDefault();
                foreach (var id in new[] { "nohesi_porsche_gt3rs", "ks_porsche_911_gt3_rs" }) pick = pick ?? cars.FirstOrDefault(c => c.Id == id);
                TownCar.ItemsSource = cars;
                TownCar.SelectedItem = pick ?? cars.FirstOrDefault();
            }
        }

        async void OnOpen(object s, RoutedEventArgs e) { Open.IsEnabled = false; await Engine.I.OpenCm(); Open.IsEnabled = true; }
        void OnAuto(object s, RoutedEventArgs e) { Engine.I.Set("auto", Auto.IsChecked == true ? "oui" : null); }
        async void OnFolder(object s, RoutedEventArgs e) {
            var d = new Microsoft.Win32.OpenFileDialog { Title = "Montre-moi acs.exe, dans le dossier d'Assetto Corsa", Filter = "Assetto Corsa|acs.exe" };
            if (d.ShowDialog() == true) await Engine.I.UseFolder(d.FileName);
        }
        async void OnCm(object s, RoutedEventArgs e) {
            var d = new Microsoft.Win32.OpenFileDialog { Title = "Montre-moi Content Manager", Filter = "Content Manager|*.exe" };
            if (d.ShowDialog() == true) await Engine.I.UseCm(d.FileName);
        }
        async void OnCpp(object s, RoutedEventArgs e) { ((Button)s).IsEnabled = false; await Engine.I.GetCpp(); }
        async void OnCsp(object s, RoutedEventArgs e) {
            if (await Engine.I.OpenCm("acmanager://csp/install?version=" + Game.CspBuild)) Engine.I.Say("Content Manager va te demander si tu veux installer la version de CSP : réponds Yes. Je continue tout seul dès que c'est fini.");
        }
        async void OnTown(object s, RoutedEventArgs e) {
            var car = TownCar.SelectedItem as Car;
            if (car == null) return;
            if (!Parts.DirectX(Engine.I.Ac)) { Engine.I.Say("Il manque DirectX. Lance d'abord le jeu une fois depuis Steam, c'est lui qui l'installe.", true); return; }
            if (await Engine.I.OpenCm(Game.Drive(Engine.I.Ac, Game.Cfg(), "montarnaud", car, 43.6488, 3.6981))) Engine.I.Say("Direction Montarnaud en " + car.Name + ".");
        }
        void OnPick(object s, RoutedEventArgs e) {
            var d = new Microsoft.Win32.OpenFileDialog { Title = "Quel mod ?", Filter = "Mods|*.zip;*.7z;*.rar|Tous les fichiers|*.*", Multiselect = true, InitialDirectory = Game.Downloads() };
            if (d.ShowDialog() == true) ((MainWindow)Window.GetWindow(this)).Take(d.FileNames);
        }
        async void OnSettle(object s, RoutedEventArgs e) {
            if (await Engine.I.Do(() => { Game.Settle(System.Reflection.Assembly.GetExecutingAssembly().Location); })) Engine.I.Say("C'est fait. Tu peux supprimer le fichier téléchargé et lancer Paddock depuis le bureau.");
            Refresh();
        }
        async void OnDiagnose(object s, RoutedEventArgs e) {
            var E = Engine.I;
            if (await E.Do(() => { Game.Diagnose(E.Ac, E.Cm, E.Store); })) { E.Say("Paddock-diagnostic.txt est dans Téléchargements."); Process.Start("explorer.exe", "/select,\"" + Path.Combine(Game.Downloads(), "Paddock-diagnostic.txt") + "\""); }
        }
        void OnLog(object s, RoutedEventArgs e) { var f = Path.Combine(Engine.I.Store, "paddock.log"); if (File.Exists(f)) Process.Start("notepad.exe", "\"" + f + "\""); }
    }
}
