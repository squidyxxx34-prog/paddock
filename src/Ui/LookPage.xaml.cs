using System;
using System.Collections.Generic;
using System.Linq;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Shapes;

namespace Paddock {
    public partial class LookPage : UserControl, IPage {
        static readonly KeyValuePair<Kaze.Level, string>[] About = {
            new KeyValuePair<Kaze.Level, string>(Kaze.Level.Light, "L'essentiel de la lumière, pour le plus d'images par seconde."),
            new KeyValuePair<Kaze.Level, string>(Kaze.Level.Balanced, "Ombres de contact, reflets, lissage."),
            new KeyValuePair<Kaze.Level, string>(Kaze.Level.Ultra, "Celui de ton Mac. Ombres fines, phares avec leurs ombres."),
            new KeyValuePair<Kaze.Level, string>(Kaze.Level.Max, "Réservé au PC : reflets et ombres de contact en pleine résolution."),
            new KeyValuePair<Kaze.Level, string>(Kaze.Level.Cinema, "Look film : flou de vitesse, reflets étirés, bandes noires en replay."),
        };
        readonly Dictionary<Kaze.Level, RadioButton> cards = new Dictionary<Kaze.Level, RadioButton>();
        bool filling;

        public LookPage() {
            InitializeComponent();
            foreach (var a in About) {
                var l = a.Key;
                var dots = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 12, 0, 0), ToolTip = "Ce que ça demande à la carte graphique" };
                int cost = l == Kaze.Level.Light ? 1 : l == Kaze.Level.Balanced ? 2 : l == Kaze.Level.Max ? 4 : 3;
                for (var i = 0; i < 4; i++) dots.Children.Add(new Rectangle { Width = 16, Height = 4, RadiusX = 2, RadiusY = 2, Margin = new Thickness(0, 0, 4, 0), Fill = (Brush)FindResource(i < cost ? "Sun" : "LineStrong") });
                var g = new Grid { MinHeight = 118 };
                g.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto }); g.RowDefinitions.Add(new RowDefinition()); g.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
                g.Children.Add(new TextBlock { Text = Kaze.Names[l], FontSize = 16.5, FontWeight = FontWeights.SemiBold });
                var t = new TextBlock { Text = a.Value, TextWrapping = TextWrapping.Wrap, FontSize = 12.5, LineHeight = 17, Foreground = (Brush)FindResource("Dim"), Margin = new Thickness(0, 5, 0, 0) };
                Grid.SetRow(t, 1); g.Children.Add(t);
                Grid.SetRow(dots, 2); g.Children.Add(dots);
                var b = new RadioButton { Style = (Style)FindResource("LevelCard"), Content = g, GroupName = "kaze" };
                System.Windows.Automation.AutomationProperties.SetName(b, "Kaze " + Kaze.Names[l]);
                b.Checked += async (s, e) => { if (filling) return; Levels.IsEnabled = false; await Engine.I.SetKaze(l); Levels.IsEnabled = true; };
                cards[l] = b;
                Levels.Children.Add(b);
            }
        }

        public void Shown() { Refresh(); Dials(); }
        public void Refresh() {
            var E = Engine.I;
            var cfg = E.Ac == null ? null : Game.Cfg();
            Kaze.Level l;
            var on = Kaze.Active(cfg);
            filling = true;
            foreach (var c in cards) c.Value.IsChecked = on && Enum.TryParse(E.Get("kaze"), out l) && l == c.Key;
            filling = false;
            Off.IsEnabled = Kaze.CanRestore(cfg);
            Others.Children.Clear();
            if (E.Ac == null) { Others.Children.Add(new TextBlock { Text = "Assetto Corsa n'est pas encore trouvé.", Foreground = (Brush)FindResource("Dim") }); return; }
            var now = cfg == null || Ini.At(cfg, "extension/weather_fx.ini", "BASIC", "ENABLED") == "0" ? null : Ini.At(cfg, "extension/weather_fx.ini", "BASIC", "IMPLEMENTATION") ?? "base";
            foreach (var s in Kaze.Styles(E.Ac).Concat(new string[] { null })) {
                var style = s;
                var b = new RadioButton { Style = (Style)FindResource("Choice"), GroupName = "autres", Content = s == "base" ? "Simple (CSP)" : s ?? "Sans météo CSP", Margin = new Thickness(0, 0, 8, 8) };
                b.IsChecked = !on && cfg != null && s == now;
                b.Checked += async (o, e) => await Engine.I.SetStyle(style);
                Others.Children.Add(b);
            }
        }

        void Dials() {
            var cfg = Engine.I.Ac == null ? null : Game.Cfg();
            Func<string, double, double> v = (k, d) => (cfg == null ? null : Ini.Real(Ini.At(cfg, Kaze.Settings, "KAZE", k))) * 100 ?? d;
            Fog.Value = v("FOG", 50); Haze.Value = v("HAZE", 25); Sun.Value = v("SUN", 100); Mood.Value = v("COLOR", 100);
        }
        async void OnDials(object s, RoutedEventArgs e) {
            if (!Engine.I.Need()) return;
            var rows = new[] { new { K = "FOG", V = Fog.Value }, new { K = "HAZE", V = Haze.Value }, new { K = "SUN", V = Sun.Value }, new { K = "COLOR", V = Mood.Value } }.Select(x => new[] { Kaze.Settings, "KAZE", x.K, Ini.Num(x.V / 100) }).ToArray();
            if (await Engine.I.Do(() => Ini.Write(Game.CfgOrFail(), rows))) Engine.I.Say(Kaze.Active(Game.Cfg()) ? "Réglé. Lance une nouvelle course pour le voir." : "C'est noté, mais Kaze n'est pas activé : choisis un niveau au-dessus.");
        }
        async void OnOff(object s, RoutedEventArgs e) { await Engine.I.SetKaze(null); }
    }
}
