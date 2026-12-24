using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Threading;

namespace Paddock {
    public partial class GaragePage : UserControl, IPage {
        List<Car> all = new List<Car>();
        readonly DispatcherTimer watch = new DispatcherTimer { Interval = TimeSpan.FromSeconds(3) };
        bool busy, filling;
        string wanted; Tune after; int files = -1, packed;

        public GaragePage() {
            InitializeComponent();
            foreach (var p in Tune.Presets) {
                var t = p.Value;
                var b = new Button { Content = p.Key, Margin = new Thickness(0, 0, 8, 8), Padding = new Thickness(14, 7, 14, 7), FontSize = 13.5 };
                b.Click += (s, e) => Put(t);
                Presets.Children.Add(b);
            }
            Put(new Tune());
            watch.Tick += async (s, e) => await Watching();
        }

        Car Current { get { return Cars.SelectedItem as Car; } }
        void Put(Tune t) { Power.Value = t.Power; Mass.Value = t.Mass; Grip.Value = t.Grip; Brakes.Value = t.Brakes; Aero.Value = t.Aero; Speed.Value = t.Speed; }
        Tune Dials() { return new Tune(Power.Value, Mass.Value, Grip.Value, Brakes.Value, Aero.Value, Speed.Value); }

        public void Refresh() { if (all.Count == 0 && IsVisible) Shown(); }
        public async void Shown() { await Reload(); }

        async Task Reload() {
            var ac = Engine.I.Ac;
            if (ac != null) all = (await Task.Run(() => Garage.List(ac))).Where(c => c.State != CarState.Tuned).ToList();
            Empty.Visibility = all.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
            Right.Visibility = Cars.Visibility = Search.Visibility = all.Count == 0 ? Visibility.Collapsed : Visibility.Visible;
            Filter();
        }
        void Filter() {
            var id = Current?.Id;
            var q = Search.Text.Trim();
            Func<string, bool> has = s => System.Globalization.CultureInfo.CurrentCulture.CompareInfo.IndexOf(s ?? "", q, System.Globalization.CompareOptions.IgnoreCase | System.Globalization.CompareOptions.IgnoreNonSpace) >= 0;
            filling = true;
            Cars.ItemsSource = q == "" ? all : all.Where(c => q.Split(' ').All(w => w == "" || has(c.Name) || has(c.Brand) || has(c.Id)) || has(c.Name)).ToList();
            filling = false;
            var list = (List<Car>)Cars.ItemsSource;
            Cars.SelectedItem = list.FirstOrDefault(c => c.Id == id) ?? list.FirstOrDefault(c => c.State == CarState.Ready) ?? list.FirstOrDefault();
            if (Current != null && id == Current.Id) Draw(false);
        }
        void OnSearch(object s, TextChangedEventArgs e) { Filter(); }
        void OnCar(object s, SelectionChangedEventArgs e) { if (!filling && Current != null) Draw(true); }

        async void Draw(bool changed) {
            var c = Current;
            CarName.Text = c.Name;
            var saved = Garage.Saved(Engine.I.Ac, c.Id);
            CarNote.Text = c.State == CarState.Packed ? "Ses données sont encore emballées" : saved != null ? "Déjà tunée : la recréer remplace la copie" : "Prête à être tunée";
            Build.Content = wanted != null ? "Annuler" : c.State == CarState.Packed ? "Extraire et tuner" : saved != null ? "Recréer la version tunée" : "Créer la version tunée";
            Build.IsEnabled = !busy;
            Discard.IsEnabled = !busy;
            Discard.Visibility = saved != null ? Visibility.Visible : Visibility.Collapsed;
            if (!changed) return;
            if (wanted == null) Put(saved ?? new Tune());
            Photo.Background = null;
            var img = await Task.Run(() => {
                try {
                    var p = c.Preview;
                    if (p == null) return null;
                    var b = new BitmapImage();
                    b.BeginInit(); b.CacheOption = BitmapCacheOption.OnLoad; b.DecodePixelWidth = 900; b.StreamSource = new MemoryStream(Disk.Bytes(p)); b.EndInit(); b.Freeze();
                    return b;
                } catch (Exception e) when (e is IOException || e is NotSupportedException || e is ArgumentException || e is FileFormatException) { return null; }
            });
            if (Current == c && img != null) Photo.Background = new ImageBrush(img) { Stretch = Stretch.UniformToFill, AlignmentY = AlignmentY.Center };
        }

        async void OnAgain(object s, RoutedEventArgs e) { await Reload(); Engine.I.Say(all.Count + " voitures, dont " + all.Count(c => c.State == CarState.Packed) + " à extraire."); }

        async void OnBuild(object s, RoutedEventArgs e) {
            var c = Current;
            if (c == null || busy) return;
            if (wanted != null) { Stop(); Engine.I.Say("J'arrête d'attendre."); return; }
            if (c.State == CarState.Packed) {
                // Content Manager does the unpacking, for every car at once. Paddock watches, and makes the tuned copy
                // that was asked for as soon as its car is ready.
                wanted = c.Id; after = Dials(); files = -1; packed = all.Count(x => x.State == CarState.Packed);
                Help.Visibility = Visibility.Visible;
                await Dispatcher.BeginInvoke(new Action(() => Help.BringIntoView()), DispatcherPriority.Background);
                Draw(false);
                watch.Start();
                await Engine.I.OpenCm();
                Engine.I.Say("J'attends que Content Manager extraie « " + c.Name + " ».");
                return;
            }
            if (Stock(Dials()) && !c.Twin) { Engine.I.Say("Rien n'est réglé pour l'instant : prends un préréglage ou bouge un curseur.", true); return; }
            await Make(c, Dials());
        }
        static bool Stock(Tune t) { return new[] { t.Power, t.Mass, t.Grip, t.Brakes, t.Aero, t.Speed }.All(x => x == 100); }

        async void OnDiscard(object s, RoutedEventArgs e) {
            var c = Current;
            if (c == null || busy) return;
            busy = true; Draw(false);
            var ok = await Engine.I.Do(() => Garage.Discard(Engine.I.Ac, c.Id));
            busy = false;
            if (ok) { Put(new Tune()); Engine.I.Say("La copie tunée de « " + c.Name + " » est supprimée. L'original n'a pas bougé."); }
            await Reload();
            if (Current != null) Draw(false);
        }
        async Task Make(Car c, Tune t) {
            busy = true; Build.IsEnabled = false;
            Build.Content = "Création en cours…";
            var ok = await Engine.I.Do(() => { Garage.Build(Engine.I.Ac, c.Id, t); });
            busy = false;
            if (ok) Engine.I.Say("Prête : « " + c.Name + " (Tune) ». Si elle n'apparaît pas dans Content Manager, ferme-le et rouvre-le.");
            await Reload();
            if (Current != null) Draw(false);
        }
        void Stop() { watch.Stop(); wanted = null; after = null; Help.Visibility = Visibility.Collapsed; if (Current != null) Draw(false); }

        async Task Watching() {
            if (wanted == null || busy) return;
            string id = wanted, data = Path.Combine(Engine.I.Ac, "content", "cars", id, "data");
            var n = Disk.Names(data).Length;
            var left = await Task.Run(() => Garage.List(Engine.I.Ac).Count(x => x.State == CarState.Packed));
            if (wanted != id) return;
            Watch.Text = left < packed ? (packed - left) + " voiture(s) extraite(s), il en reste " + left + "." : "Je surveille, et je crée ta version tunée tout seul.";
            if (File.Exists(Path.Combine(data, "car.ini")) && n == files) {   // nothing is being written any more
                var t = after;
                Stop();
                await Reload();
                var c = all.FirstOrDefault(x => x.Id == id);
                if (c == null) return;
                Cars.SelectedItem = c; Put(t);
                if (Stock(t)) Engine.I.Say("« " + c.Name + " » est extraite. Règle-la, puis crée ta version tunée."); else await Make(c, t);
            }
            files = n;
        }
    }
}
