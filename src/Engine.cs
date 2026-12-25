using System;
using System.Collections.Generic;
using System.IO;
using System.IO.Compression;
using System.Linq;
using System.Reflection;
using System.Threading.Tasks;
using System.Windows.Threading;

namespace Paddock {
    /// <summary>What the pages share: where the game is, what is switched on, and one line of text to tell the person.</summary>
    public sealed class Engine : IDisposable {
        public static Engine I;
        readonly Dispatcher ui;
        readonly Dictionary<string, object> state;
        Solo solo;
        public readonly string Store = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Paddock");
        public string Res { get; private set; }
        public string Ac { get; private set; }
        public string Cm { get; private set; }
        public Game.Csp Csp { get; private set; }
        public bool Looked { get; private set; }
        public Catalog Catalog = new Catalog();
        public event Action Changed;
        public event Action<string, bool> Said;

        public Engine(Dispatcher ui) {
            this.ui = ui;
            Directory.CreateDirectory(Store);
            state = Json.Try(Ini.Load(StatePath)) as Dictionary<string, object> ?? new Dictionary<string, object>();
        }

        // What Paddock remembers ------------------------------------------------------------------------------
        string StatePath { get { return Path.Combine(Store, "etat.json"); } }
        public string Get(string k) { lock (state) return state.Str(k); }
        public void Set(string k, string v) {
            lock (state) {
                if (state.Str(k) == v) return;
                if (v == null) state.Remove(k); else state[k] = v;
                Disk.Save(StatePath, Json.Write(state));
            }
        }

        // Talking ---------------------------------------------------------------------------------------------
        public void Log(string s) {
            try { lock (state) File.AppendAllText(Path.Combine(Store, "paddock.log"), DateTime.Now.ToString("dd/MM HH:mm:ss ") + s + "\r\n"); } catch (IOException) { }
        }
        public void Say(string s, bool bad = false) { Log((bad ? "! " : "") + s); ui.BeginInvoke(new Action(() => Said?.Invoke(s, bad))); }
        public void Tell() { ui.BeginInvoke(new Action(() => Changed?.Invoke())); }

        /// <summary>Runs something long, and says what went wrong if it does. True when it worked.</summary>
        public async Task<bool> Do(Action work) { return await Do(() => { work(); return Task.FromResult(0); }); }
        public async Task<bool> Do(Func<Task> work) {
            try { await Task.Run(work); return true; }
            catch (Failure f) { Say(f.Message, true); }
            catch (UnauthorizedAccessException e) { Log(e.ToString()); Say("Windows refuse l'accès à un fichier. Ferme le jeu et Content Manager, puis réessaie.", true); }
            catch (IOException e) { Log(e.ToString()); Say("Problème de fichier : " + e.Message, true); }
            catch (System.ComponentModel.Win32Exception e) { Log(e.ToString()); Say("Windows n'a pas pu l'ouvrir : " + e.Message, true); }
            return false;
        }

        // Finding ---------------------------------------------------------------------------------------------
        void Unpack() {
            using (var s = Assembly.GetExecutingAssembly().GetManifestResourceStream("res.zip")) {
                var dir = Path.Combine(Store, "res");
                var mark = Path.Combine(dir, ".version");
                var mine = Game.Version + " " + s.Length + " " + File.GetLastWriteTimeUtc(Assembly.GetExecutingAssembly().Location).Ticks;
                if (Ini.Load(mark) != mine) {
                    Disk.Drop(dir);
                    using (var z = new ZipArchive(s)) z.ExtractToDirectory(dir);
                    Disk.Save(mark, mine);
                }
                Res = dir;
            }
        }

        public async Task Look() {
            await Task.Run(() => {
                try {
                    if (Res == null) { Unpack(); Catalog = Catalog.Load(Res); }
                    Ac = Game.Find(Get("jeu"));
                    if (Ac != null) Set("jeu", Ac);
                    Cm = Game.FindCm(Ac, Get("cm"), Store);
                    if (Cm != null) Set("cm", Cm);
                    Csp = Ac == null ? null : Game.Patch(Ac);
                    Log("jeu : " + (Ac ?? "introuvable") + " | Content Manager : " + (Cm ?? "introuvable") + " | CSP : " + (Csp == null ? "absent" : Csp.Name + " (" + Csp.Build + ")") + " | Visual C++ 32 bits : " + (Parts.Cpp ? "oui" : "NON") + " | DirectX 2010 : " + (Parts.DirectX(Ac) ? "oui" : "NON"));
                } catch (Exception e) when (e is IOException || e is UnauthorizedAccessException || e is InvalidDataException) { Log(e.ToString()); Say("Démarrage incomplet : " + e.Message, true); }
                Looked = true;
                Tell();
                if (Ac != null && Csp != null) Update();
                if (Ac != null && solo == null) solo = new Solo(Ac, Path.Combine(Store, "circuit.json"), () => { var c = Game.Cfg(); return c == null ? null : Path.Combine(c, "race.ini"); }, Log);
            });
            Tell();
        }

        /// <summary>Custom Shaders Patch just installed by Content Manager: carry on without a restart.</summary>
        public async void Recheck() {
            if (!Looked || Ac == null || checking || Csp != null && Csp.Build >= Game.CspBuild) return;
            checking = true;
            var now = await Task.Run(() => Game.Patch(Ac));
            if (now != null && now.Build != (Csp == null ? 0 : Csp.Build)) {
                await Task.Delay(4000);   // the version is written first, the rest follows
                await Look();
                if (Csp != null) Say("Custom Shaders Patch " + Csp.Name + " est installé. Les crashs et le HUD sont en place.");
            }
            checking = false;
        }
        bool checking;

        /// <summary>A part of Windows was installed while Paddock was open: the pages say so without a restart.</summary>
        public void Watch() {
            if (!Looked) return;
            var now = Parts.Cpp + " " + Parts.DirectX(Ac);
            if (parts != null && parts != now) Tell();
            parts = now;
        }
        string parts;

        /// <summary>Brings what Paddock put in the game up to date with this version, and with what was chosen.</summary>
        void Update() {
            if (Game.Racing) { Log("Une course est en cours : mises à jour au prochain démarrage"); return; }
            Action<string, Action> each = (what, a) => { try { a(); } catch (Exception e) when (e is Failure || e is IOException || e is UnauthorizedAccessException) { Log(what + " : " + e.Message); } };
            each("Kaze", () => {
                if (Kaze.Refresh(Ac, Res)) Log("Kaze mis à jour");
                var cfg = Game.Cfg();
                Kaze.Level l;
                if (cfg != null && Kaze.Active(cfg) && Get("kaze-recette") != KazeRecipe && Enum.TryParse(Get("kaze"), out l)) { Kaze.Apply(l, cfg); Set("kaze-recette", KazeRecipe); Log("Kaze " + Kaze.Names[l] + " remis à jour"); }
            });
            each("Kaze Crash", () => {
                if (Get("crashs") == "off") return;
                if (Get("crashs") == null && !GameApp.Crash.Installed(Ac)) { GameApp.CrashOn(Ac, Res, 0.8); Log("Kaze Crash installé"); }
                else if (GameApp.Crash.Refresh(Ac, Res)) Log("Kaze Crash mis à jour");
                Set("crashs", "on");
            });
            each("Kaze HUD", () => {
                if (Get("hud") == "off") return;
                if (GameApp.Hud.Refresh(Ac, Res)) Log("Kaze HUD installé");
                Set("hud", "on");
            });
            each("Paddock", () => { if (Game.Renew(Assembly.GetExecutingAssembly().Location)) Log("Paddock du menu Démarrer remplacé par celui-ci"); });
            each("Garage", () => { var n = Garage.Refresh(Ac); if (n > 0) Log(n + " voiture(s) tunée(s) mise(s) à jour"); });
        }
        const string KazeRecipe = "1";   // raise it when the levels change: what was chosen is then applied again

        public bool Need() {
            if (Ac != null) return true;
            Say(Looked ? "Assetto Corsa est introuvable. Choisis son dossier sur l'accueil." : "Je cherche encore le jeu, une seconde.", true);
            Tell();   // the button that was pressed goes back to what is true
            return false;
        }

        // Doing -----------------------------------------------------------------------------------------------
        public async Task SetKaze(Kaze.Level? l) {
            if (!Need()) return;
            await Do(() => {
                var cfg = Game.CfgOrFail();
                if (l != null) {
                    if (!Kaze.Installed(Ac)) Kaze.Install(Ac, Res); else Kaze.Refresh(Ac, Res);
                    Kaze.Apply(l.Value, cfg);
                    Set("kaze", l.Value.ToString()); Set("kaze-recette", KazeRecipe);
                    Say("Kaze " + Kaze.Names[l.Value] + " est prêt. Lance une nouvelle course pour le voir.");
                } else {
                    Say(Kaze.Restore(cfg) ? "Kaze est coupé, tes réglages d'avant sont revenus." : "Kaze n'était pas activé.");
                    Set("kaze", null);
                }
                GameApp.Crash.Set(Ac, "BARS", l == Kaze.Level.Cinema ? "1" : "0");
            });
            Tell();
        }
        public async Task SetStyle(string style) {
            if (!Need()) return;
            await Do(() => {
                Kaze.Other(Ac, Game.CfgOrFail(), style);
                Set("kaze", null);
                GameApp.Crash.Set(Ac, "BARS", "0");
                Say(style == null ? "Météo CSP coupée : image simple, pas de nuit." : "Ambiance « " + style + " » choisie. Lance une nouvelle course pour la voir.");
            });
            Tell();
        }
        public async Task SetCrash(double? force) {
            if (!Need()) return;
            await Do(() => {
                if (force != null) { GameApp.CrashOn(Ac, Res, force.Value); Set("crashs", "on"); Say("Les crashs sont activés. Lance une nouvelle course."); }
                else { GameApp.Crash.Remove(Ac); Set("crashs", "off"); Say("Les crashs sont coupés."); }
            });
            Tell();
        }
        public async Task SetHud(bool on) {
            if (!Need()) return;
            await Do(() => {
                if (on) GameApp.HudOn(Ac, Res); else GameApp.Hud.Remove(Ac);
                Set("hud", on ? "on" : "off");
                Say(on ? "Le HUD est activé. Lance une nouvelle course." : "Le HUD est coupé.");
            });
            Tell();
        }

        async Task FetchCpp() {
            Say("J'installe Visual C++ 32 bits, un composant Microsoft dont Content Manager a besoin. Réponds Oui quand Windows demande l'autorisation.");
            await Parts.GetCpp(Store, Log);
            Say("Visual C++ est installé, Content Manager peut démarrer.");
        }
        public async Task GetCpp() { await Do(FetchCpp); Tell(); }
        public async Task FromSteam() { if (await Do(Game.FromSteam)) Say("Steam installe DirectX, puis ouvre le jeu. Ferme le jeu quand il s'affiche, et reviens ici."); }

        /// <summary>Opens Content Manager, with files to install or a link. Fetches the official one if this PC has none, and what it needs to start.</summary>
        public async Task<bool> OpenCm(params string[] args) {
            var ok = await Do(async () => {
                if (!Game.IsCm(Cm)) {
                    Say("Je télécharge Content Manager, version officielle…");
                    Cm = await Game.GetCm(Store);
                    Set("cm", Cm);
                }
                if (!Parts.Cpp && !Game.CmRunning(Cm)) await FetchCpp();
                Game.StartSteam();
                Game.OpenCm(Cm, args);
            });
            if (ok && args.Length == 0) Say("Content Manager s'ouvre. Garde Paddock ouvert, même réduit : c'est lui qui active les dégâts sur la conduite.");
            Tell();
            return ok;
        }
        public async Task UseFolder(string p) {
            if (File.Exists(p)) p = Path.GetDirectoryName(p);
            if (!Game.IsGame(p)) { Say("Ce dossier ne contient pas Assetto Corsa. Choisis celui où se trouve acs.exe.", true); return; }
            Set("jeu", p);
            solo?.Dispose(); solo = null;
            await Look();
            Say("Assetto Corsa trouvé.");
        }
        public async Task UseCm(string p) {
            if (!Game.IsCm(p)) { Say("Ce fichier n'est pas Content Manager.", true); return; }
            Set("cm", p);
            await Look();
        }

        public void Dispose() { solo?.Dispose(); solo = null; }
    }
}
