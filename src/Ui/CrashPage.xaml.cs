using System;
using System.Windows;
using System.Windows.Controls;

namespace Paddock {
    public partial class CrashPage : UserControl, IPage {
        bool filling = true;
        public CrashPage() { InitializeComponent(); filling = false; }
        public void Shown() { Refresh(); }

        public void Refresh() {
            var ac = Engine.I.Ac;
            filling = true;
            var on = ac != null && GameApp.Crash.Installed(ac);
            var force = on ? Ini.Real(GameApp.Crash.Get(ac, "FORCE")) ?? 1 : 0;
            Real.IsChecked = on && Math.Abs(force - 0.8) < 0.01;
            Hard.IsChecked = on && Math.Abs(force - 1.2) < 0.01;
            None.IsChecked = ac != null && !on;
            Force.Text = on && Real.IsChecked != true && Hard.IsChecked != true ? "Réglé en jeu sur " + (force * 100).ToString("0") + " %" : "";
            Phys.IsChecked = on && GameApp.Crash.Get(ac, "PHYS") != "0";
            Phys.IsEnabled = on;
            var hud = ac != null && GameApp.Hud.Installed(ac) && GameApp.Hud.Get(ac, "ON") != "0";
            HudOn.IsChecked = hud;
            HudOff.IsChecked = ac != null && !hud;
            filling = false;
        }

        async void Crash(double? force) { if (!filling) await Engine.I.SetCrash(force); }
        void OnReal(object s, RoutedEventArgs e) { Crash(0.8); }
        void OnHard(object s, RoutedEventArgs e) { Crash(1.2); }
        void OnNone(object s, RoutedEventArgs e) { Crash(null); }
        async void OnPhys(object s, RoutedEventArgs e) {
            var on = Phys.IsChecked == true;
            if (await Engine.I.Do(() => { GameApp.Crash.Set(Engine.I.Ac, "PHYS", on ? "1" : "0"); if (on) GameApp.Crash.Set(Engine.I.Ac, "BLOCKED_PHYS", "0"); })) Engine.I.Say(on ? "Les dégâts changeront la conduite dès la prochaine course solo." : "Les dégâts ne changent plus la conduite.");
            Engine.I.Tell();
        }
        async void OnHudOn(object s, RoutedEventArgs e) { if (!filling) await Engine.I.SetHud(true); }
        async void OnHudOff(object s, RoutedEventArgs e) { if (!filling) await Engine.I.SetHud(false); }
    }
}
