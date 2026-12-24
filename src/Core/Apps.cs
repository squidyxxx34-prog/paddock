using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;

namespace Paddock {
    /// <summary>The two apps Paddock puts in the game: Kaze Crash bends cars and barriers, Kaze HUD draws the dashboard.</summary>
    public sealed class GameApp {
        public static readonly GameApp Crash = new GameApp("KazeCrash", "crash", "CRASH"), Hud = new GameApp("KazeHUD", "hud", "HUD");
        readonly string name, asset, section;
        GameApp(string name, string asset, string section) { this.name = name; this.asset = asset; this.section = section; }

        string Folder(string ac) { return Path.Combine(ac, "apps", "lua", name); }
        string Settings(string ac) { return Path.Combine(Folder(ac), "settings.ini"); }
        public bool Installed(string ac) { return File.Exists(Path.Combine(Folder(ac), name + ".lua")); }

        /// <summary>Copies the app into the game. Choices made in the game's own window are kept, except the ones asked for here.</summary>
        public void Install(string ac, string res, params string[] set) {
            if (!Directory.Exists(Path.Combine(ac, "extension", "lua"))) throw new Failure("Installe d'abord Custom Shaders Patch dans Content Manager.");
            string dst = Folder(ac), tmp = dst + ".tmp";
            var ini = Ini.Load(Settings(ac)) ?? Ini.Load(Path.Combine(res, asset, "settings.ini")) ?? "";
            for (var i = 0; i + 1 < set.Length; i += 2) ini = Ini.Set(ini, section, set[i], set[i + 1]);
            Disk.Drop(tmp);
            Disk.Copy(Path.Combine(res, asset), tmp);
            Disk.Save(Path.Combine(tmp, "settings.ini"), ini);
            Disk.Swap(tmp, dst);
        }
        public void Remove(string ac) { Disk.Drop(Folder(ac)); }

        /// <summary>First launch: installs it. After an update of Paddock: replaces it.</summary>
        public bool Refresh(string ac, string res) {
            var mine = Disk.Bytes(Path.Combine(res, asset, name + ".lua"));
            if (mine == null || !Directory.Exists(Path.Combine(ac, "extension", "lua")) || Disk.Same(mine, Disk.Bytes(Path.Combine(Folder(ac), name + ".lua")))) return false;
            Install(ac, res);
            return true;
        }

        public string Get(string ac, string key) { var s = Ini.Load(Settings(ac)); return s == null ? null : Ini.Value(s, section, key); }
        public void Set(string ac, string key, string value) {
            var s = Ini.Load(Settings(ac));
            if (s != null) Disk.Save(Settings(ac), Ini.Set(s, section, key, value));
        }

        // Kaze Crash -------------------------------------------------------------------------------------

        public static void CrashOn(string ac, string res, double force) {
            Crash.Install(ac, res, "FORCE", Ini.Num(force), "CAR", "1", "TRACK", "1", "PARTS", "1", "PHYS", "1", "BLOCKED_PHYS", "0", "BLOCKED_PARTS", "0", "BLOCKED_CAR", "0", "BLOCKED_TRACK", "0", "BLOCKED_LIGHT", "0");
        }
        public static void HudOn(string ac, string res) { Hud.Install(ac, res, "ON", "1", "BLOCKED", "0"); }
    }

    /// <summary>
    /// Lets Kaze Crash touch the driving physics, in solo races only. The game asks the track for that permission, in a
    /// file that online servers compare: so it is given when a solo race starts, and the track gets its own file back,
    /// byte for byte, a few minutes later or as soon as an online race starts.
    /// </summary>
    public sealed class Solo : IDisposable {
        readonly string ac, keep;
        readonly Func<string> race;
        readonly Action<string> log;
        readonly System.Threading.AutoResetEvent wake = new System.Threading.AutoResetEvent(false);
        readonly System.Threading.Thread thread;
        FileSystemWatcher watcher;
        volatile bool stop;
        public static double Minutes = 4;

        public Solo(string ac, string keep, Func<string> race, Action<string> log) {
            this.ac = ac; this.keep = keep; this.race = race; this.log = log;
            thread = new System.Threading.Thread(Loop) { IsBackground = true, Name = "Solo", Priority = System.Threading.ThreadPriority.AboveNormal };
            thread.Start();
        }

        public static string Patched(string s) {
            if (Ini.Value(s, "SURFACE_0", "KEY") == null) return null;
            var pitch = Ini.Value(s, "SURFACE_0", "WAV_PITCH");
            if (pitch == null || !pitch.ToLowerInvariant().StartsWith("extended")) s = Ini.Set(s, "SURFACE_0", "WAV_PITCH", "extended-0");
            return Ini.Set(s, "_SCRIPTING_PHYSICS", "ALLOW_APPS", "1");
        }

        /// <summary>The track file of the race about to start, when it is a solo one.</summary>
        public static string Target(string ac, string race) {
            if (Ini.Value(race, "REMOTE", "ACTIVE") == "1" || Ini.Value(race, "REPLAY", "ACTIVE") == "1") return null;
            string track = Ini.Value(race, "RACE", "TRACK") ?? "", layout = Ini.Value(race, "RACE", "CONFIG_TRACK") ?? "";
            if (track == "" || !Plain(track) || !Plain(layout)) return null;
            var d = Path.Combine(ac, "content", "tracks", track.Replace('/', '\\'));
            var f = Path.Combine(layout == "" ? d : Path.Combine(d, layout), "data", "surfaces.ini");
            return File.Exists(f) ? f : null;
        }
        static bool Plain(string p) { return !p.Contains("..") && !p.Contains(":") && !p.StartsWith("/") && !p.StartsWith("\\") && p.IndexOfAny(Path.GetInvalidPathChars()) < 0; }

        bool Wanted() { return GameApp.Crash.Installed(ac) && GameApp.Crash.Get(ac, "PHYS") != "0"; }

        public static bool Open(string file, string keep) {
            var old = Disk.Bytes(file);
            var t = Ini.Read(file);
            var text = t == null ? null : Patched(t.S);
            if (text == null) return false;
            var neu = Ini.Encode(text, t.E);
            if (Disk.Same(old, neu)) return false;
            // What to give back goes to the disk first, in case Paddock or the PC stops
            Disk.Save(keep, Json.Write(new Dictionary<string, object> { { "file", file }, { "old", Convert.ToBase64String(old) }, { "new", Convert.ToBase64String(neu) } }));
            Disk.Save(file, neu);
            return true;
        }
        public static bool Close(string keep) {
            var p = Json.Try(Ini.Load(keep)) as IDictionary<string, object>;
            if (p == null) { if (File.Exists(keep)) Disk.Drop(keep); return false; }
            string file = p.Str("file"), old = p.Str("old"), neu = p.Str("new");
            if (file != null && old != null && neu != null && Disk.Same(Disk.Bytes(file), Convert.FromBase64String(neu)))   // changed by someone else since: theirs stays
                Disk.Save(file, Convert.FromBase64String(old));
            Disk.Drop(keep);
            return true;
        }

        void Give() { try { if (Close(keep)) log("Physique : circuit remis d'origine"); } catch (Exception e) { log("Physique : " + e.Message); } }

        void Listen(string file) {
            try {
                watcher = new FileSystemWatcher(Path.GetDirectoryName(file), Path.GetFileName(file)) { NotifyFilter = NotifyFilters.LastWrite | NotifyFilters.FileName | NotifyFilters.Size };
                FileSystemEventHandler h = (s, e) => wake.Set();
                watcher.Changed += h; watcher.Created += h;
                watcher.Renamed += (s, e) => wake.Set();
                watcher.EnableRaisingEvents = true;
            } catch (Exception e) when (e is ArgumentException || e is IOException) { watcher = null; }   // checked twice a second anyway
        }

        void Loop() {
            Give();
            string file = null;
            var seen = DateTime.MinValue;
            var until = DateTime.MaxValue;
            while (!stop) {
                try {
                    if (file == null && (file = race()) != null) { seen = Disk.Date(file); Listen(file); }
                    wake.WaitOne(400);
                    if (stop) break;
                    var d = Disk.Date(file);
                    if (file != null && d != seen && d != DateTime.MinValue) {
                        // The game reads the track about a second after this file is written: be quick, but read it whole
                        string text = null;
                        for (var i = 0; i < 20; i++) {
                            var t = Ini.Load(file);
                            if (t != null && t == text && t.Contains("[RACE]")) break;
                            text = t;
                            System.Threading.Thread.Sleep(15);
                        }
                        seen = Disk.Date(file);
                        var next = text == null ? null : Target(ac, text);
                        Give(); until = DateTime.MaxValue;
                        if (next != null && Wanted() && Open(next, keep)) {
                            until = DateTime.UtcNow.AddMinutes(Minutes);
                            log("Physique : dégâts activés pour cette course solo");
                        }
                    }
                    if (DateTime.UtcNow > until) { Give(); until = DateTime.MaxValue; }
                } catch (Exception e) { log("Physique : " + e.Message); System.Threading.Thread.Sleep(500); }
            }
            Give();
        }

        public void Dispose() {
            if (stop) return;
            stop = true; wake.Set();
            thread.Join(3000);
            if (watcher != null) watcher.Dispose();
        }
    }
}
