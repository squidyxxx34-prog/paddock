using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.IO.Compression;
using System.Linq;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;
using Microsoft.Win32;

namespace Paddock {
    /// <summary>Where things are on this PC, and how to start them.</summary>
    public static class Game {
        public const string Version = "3.0.2", AppId = "244210";
        public const string CspName = "0.2.11";     // the version Kaze, the crashes and the HUD were tuned on
        public const int CspBuild = 3465;

        static string Env(Environment.SpecialFolder f) { return Environment.GetFolderPath(f); }
        static string Key(RegistryKey root, string path, string name) {
            try { using (var k = root.OpenSubKey(path)) return k?.GetValue(name) as string; } catch (Exception e) when (e is System.Security.SecurityException || e is IOException || e is UnauthorizedAccessException) { return null; }
        }

        // Steam and the game --------------------------------------------------------------------------------

        public static string Steam() {
            var l = new[] {
                Key(Registry.CurrentUser, @"Software\Valve\Steam", "SteamPath"),
                Key(Registry.LocalMachine, @"SOFTWARE\WOW6432Node\Valve\Steam", "InstallPath"),
                Key(Registry.LocalMachine, @"SOFTWARE\Valve\Steam", "InstallPath"),
                Path.Combine(Env(Environment.SpecialFolder.ProgramFilesX86), "Steam"),
            };
            return l.Where(p => !string.IsNullOrEmpty(p)).Select(p => p.Replace('/', '\\')).FirstOrDefault(p => File.Exists(Path.Combine(p, "steam.exe")));
        }

        /// <summary>The game's folder, in whichever Steam library it was installed.</summary>
        public static string Find(string saved) {
            if (IsGame(saved)) return saved;
            var libs = new List<string>();
            var steam = Steam();
            if (steam != null) {
                libs.Add(steam);
                foreach (var f in new[] { @"steamapps\libraryfolders.vdf", @"config\libraryfolders.vdf" })
                    foreach (Match m in Regex.Matches(Ini.Load(Path.Combine(steam, f)) ?? "", "\"(?:path|\\d+)\"\\s+\"([^\"]+)\"")) libs.Add(m.Groups[1].Value.Replace(@"\\", @"\"));
            }
            foreach (var l in libs.Where(x => x.Contains(":")).Distinct(StringComparer.OrdinalIgnoreCase)) {
                var acf = Ini.Load(Path.Combine(l, "steamapps", "appmanifest_" + AppId + ".acf")) ?? "";
                var m = Regex.Match(acf, "\"installdir\"\\s+\"([^\"]+)\"");
                foreach (var name in new[] { m.Success ? m.Groups[1].Value : null, "assettocorsa" }.Where(x => x != null)) {
                    var p = Path.Combine(l, "steamapps", "common", name);
                    if (IsGame(p)) return Disk.Proper(p);
                }
            }
            var un = Key(Registry.LocalMachine, @"SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\Steam App " + AppId, "InstallLocation");
            return IsGame(un) ? Disk.Proper(un) : null;
        }
        public static bool IsGame(string p) { return !string.IsNullOrEmpty(p) && File.Exists(Path.Combine(p, "acs.exe")) && Directory.Exists(Path.Combine(p, "content")); }

        /// <summary>The game's settings, in Documents, wherever Documents is (OneDrive likes to move it).</summary>
        public static string Cfg() {
            var home = Env(Environment.SpecialFolder.UserProfile);
            return new[] { Env(Environment.SpecialFolder.MyDocuments), Path.Combine(home, "Documents"), Path.Combine(home, "OneDrive", "Documents"), Path.Combine(Environment.GetEnvironmentVariable("OneDrive") ?? home, "Documents") }
                .Where(p => !string.IsNullOrEmpty(p)).Select(p => Path.Combine(p, "Assetto Corsa", "cfg")).FirstOrDefault(p => File.Exists(Path.Combine(p, "video.ini")));
        }
        public static string CfgOrFail() {
            var c = Cfg();
            if (c == null) throw new Failure("Lance une course une première fois, puis réessaie.");
            return c;
        }

        public static string Downloads() {
            var p = Key(Registry.CurrentUser, @"Software\Microsoft\Windows\CurrentVersion\Explorer\User Shell Folders", "{374DE290-123F-4565-9164-39C4925E467B}");
            p = p == null ? null : Environment.ExpandEnvironmentVariables(p);
            return p != null && Directory.Exists(p) ? p : Path.Combine(Env(Environment.SpecialFolder.UserProfile), "Downloads");
        }

        public sealed class Csp { public string Name; public int Build; }
        public static Csp Patch(string ac) {
            var s = Ini.Load(Path.Combine(ac, "extension", "config", "data_manifest.ini"));
            if (s == null || !File.Exists(Path.Combine(ac, "dwrite.dll"))) return null;
            return new Csp { Name = Ini.Value(s, "VERSION", "SHADERS_PATCH") ?? "?", Build = (int)(Ini.Number(s, "VERSION", "SHADERS_PATCH_BUILD") ?? 0) };
        }

        // Content Manager -----------------------------------------------------------------------------------

        public static bool IsCm(string p) {
            try { return !string.IsNullOrEmpty(p) && File.Exists(p) && FileVersionInfo.GetVersionInfo(p).ProductName == "Content Manager"; } catch (Exception e) when (e is IOException || e is ArgumentException || e is UnauthorizedAccessException) { return false; }
        }
        static readonly Regex Quoted = new Regex("^\"([^\"]+)\"");

        /// <summary>The Content Manager already on this PC. It signs up for acmanager: links each time it runs, so Windows knows where it is.</summary>
        public static string FindCm(string ac, string saved, string own) {
            if (IsCm(saved)) return saved;
            foreach (var p in Process.GetProcesses().Where(x => x.ProcessName.StartsWith("Content Manager", StringComparison.OrdinalIgnoreCase))) {
                try { var f = p.MainModule.FileName; if (IsCm(f)) return f; } catch (Exception e) when (e is System.ComponentModel.Win32Exception || e is InvalidOperationException) { }
            }
            var m = Quoted.Match(Key(Registry.CurrentUser, @"Software\Classes\acmanager\shell\open\command", "") ?? "");
            if (m.Success && IsCm(m.Groups[1].Value)) return m.Groups[1].Value;
            var home = Env(Environment.SpecialFolder.UserProfile);
            var places = new[] { own, Env(Environment.SpecialFolder.DesktopDirectory), Downloads(), Env(Environment.SpecialFolder.MyDocuments), home, ac, ac == null ? null : Path.GetDirectoryName(ac),
                Path.Combine(Env(Environment.SpecialFolder.LocalApplicationData), "Programs"), Env(Environment.SpecialFolder.ProgramFiles), Env(Environment.SpecialFolder.ProgramFilesX86) }
                .Concat(DriveInfo.GetDrives().Where(d => d.DriveType == DriveType.Fixed).Select(d => d.Name)).Where(p => !string.IsNullOrEmpty(p)).Distinct(StringComparer.OrdinalIgnoreCase).ToList();
            foreach (var p in places) { var f = Within(p, 1); if (f != null) return f; }
            if (ac != null && IsCm(Path.Combine(ac, "AssettoCorsa.exe"))) return Path.Combine(ac, "AssettoCorsa.exe");   // put in place of the game's own launcher
            return null;
        }
        static string Within(string dir, int deep) {
            try {
                var f = Directory.GetFiles(dir, "Content Manager*.exe").FirstOrDefault(IsCm);
                if (f != null || deep == 0) return f;
                return Directory.GetDirectories(dir).Select(d => Within(d, deep - 1)).FirstOrDefault(x => x != null);
            } catch (Exception e) when (e is IOException || e is UnauthorizedAccessException) { return null; }
        }

        /// <summary>The untouched official download. It updates itself afterwards.</summary>
        public static async Task<string> GetCm(string own) {
            Directory.CreateDirectory(own);
            string zip = Path.Combine(own, "cm.zip"), exe = Path.Combine(own, "Content Manager.exe");
            try { await Library.Download("https://acstuff.club/app/latest.zip", zip, CancellationToken.None).ConfigureAwait(false); }
            catch (Exception e) when (e is System.Net.Http.HttpRequestException || e is TaskCanceledException || e is IOException) { throw new Failure("Téléchargement de Content Manager impossible. Vérifie ta connexion."); }
            using (var z = ZipFile.OpenRead(zip)) {
                var x = z.Entries.FirstOrDefault(e => e.Name == "Content Manager.exe");
                if (x == null) throw new Failure("Le fichier téléchargé ne contient pas Content Manager.");
                x.ExtractToFile(exe, true);
            }
            Disk.Drop(zip);
            if (!IsCm(exe)) throw new Failure("Le fichier téléchargé n'est pas Content Manager.");
            return exe;
        }

        public static bool Running(string name) {
            var l = Process.GetProcessesByName(name);
            foreach (var p in l) p.Dispose();
            return l.Length > 0;
        }
        public static bool CmRunning(string cm) { return Running("Content Manager") || cm != null && Running(Path.GetFileNameWithoutExtension(cm)); }
        public static bool Racing { get { return Running("acs") || Running("acs_x86"); } }

        public static void StartSteam() {
            var s = Steam();
            if (s == null || Running("steam") || !File.Exists(Path.Combine(s, "steam.exe"))) return;
            try { Process.Start(new ProcessStartInfo(Path.Combine(s, "steam.exe"), "-silent") { WorkingDirectory = s }); } catch (System.ComponentModel.Win32Exception) { }   // Content Manager starts it too
        }

        /// <summary>The way the game must be started once on a new PC: Steam then installs what it needs.</summary>
        public static void FromSteam() {
            var s = Steam();
            if (s == null) throw new Failure("Steam est introuvable. Ouvre-le, puis lance Assetto Corsa depuis ta bibliothèque.");
            Process.Start(new ProcessStartInfo(Path.Combine(s, "steam.exe"), "-applaunch " + AppId) { WorkingDirectory = s });
        }

        static string Arg(string a) { return "\"" + a.Replace("\"", "%22").TrimEnd('\\') + "\""; }
        /// <summary>Files to install and acmanager: links. A Content Manager already open takes them over.</summary>
        public static void OpenCm(string cm, params string[] args) {
            Process.Start(new ProcessStartInfo(cm, string.Join(" ", args.Select(Arg))) { WorkingDirectory = Path.GetDirectoryName(cm), UseShellExecute = true });
        }

        // A race straight from Paddock ----------------------------------------------------------------------

        public static string Track(string ac, string id) { var d = Path.Combine(ac, "content", "tracks", id); return Directory.Exists(d) && Directory.GetFiles(d, "*.kn5").Any() ? d : null; }

        /// <summary>A free drive, one hour, late afternoon, alone. Content Manager starts it from this link.</summary>
        public static string Drive(string ac, string cfg, string track, Car car, double lat, double lon) {
            var skin = Disk.Names(Path.Combine(car.Folder, "skins")).OrderBy(n => n, StringComparer.OrdinalIgnoreCase).FirstOrDefault(n => Directory.Exists(Path.Combine(car.Folder, "skins", n))) ?? "";
            var weathers = Disk.Names(Path.Combine(ac, "content", "weather"));
            var weather = new[] { "3_clear", "sol_01_clear" }.FirstOrDefault(weathers.Contains) ?? weathers.FirstOrDefault(w => w.Contains("clear")) ?? "3_clear";
            Func<string, string, string> was = (s, k) => cfg == null ? null : Ini.At(cfg, "race.ini", s, k);
            var zone = TimeZoneInfo.Local.GetUtcOffset(DateTime.Now).TotalSeconds;
            Func<double, string> n6 = v => v.ToString("0.######", System.Globalization.CultureInfo.InvariantCulture);
            var l = new List<string> {
                "[RACE]", "TRACK=" + track, "CONFIG_TRACK=", "MODEL=" + car.Id, "MODEL_CONFIG=", "CARS=1", "AI_LEVEL=98", "FIXED_SETUP=0", "PENALTIES=0", "SKIN=" + skin, "DRIFT_MODE=0", "RACE_LAPS=2", "JUMP_START_PENALTY=0", "",
                "[GHOST_CAR]", "RECORDING=0", "PLAYING=0", "SECONDS_ADVANTAGE=0", "LOAD=0", "FILE=", "ENABLED=0", "",
                "[REPLAY]", "FILENAME=", "ACTIVE=0", "",
                "[LIGHTING]", "SUN_ANGLE=72.39", "TIME_MULT=1.0", "CLOUD_SPEED=0.200", "__CM_WEATHER_TYPE=15", "__TRACK_GEOTAG_LAT=" + n6(lat), "__TRACK_GEOTAG_LONG=" + n6(lon),
                "__TRACK_TIMEZONE_BASE_OFFSET=3600", "__TRACK_TIMEZONE_OFFSET=" + n6(zone), "__TRACK_TIMEZONE_DTS=0", "__CM_WEATHER_CONTROLLER=" + ((cfg == null ? null : Ini.At(cfg, "extension/weather_fx.ini", "BASIC", "CONTROLLER")) ?? "base"), "",
                "[GROOVE]", "VIRTUAL_LAPS=10", "MAX_LAPS=1", "STARTING_LAPS=1", "",
                "[DYNAMIC_TRACK]", "SESSION_START=100", "SESSION_TRANSFER=100", "RANDOMNESS=0", "LAP_GAIN=1", "",
                "[REMOTE]", "ACTIVE=0", "SERVER_IP=", "SERVER_PORT=", "NAME=", "TEAM=", "GUID=", "REQUESTED_CAR=", "PASSWORD=", "",
                "[LAP_INVALIDATOR]", "ALLOWED_TYRES_OUT=-1", "",
                "[TEMPERATURE]", "AMBIENT=26", "ROAD=35", "",
                "[WEATHER]", "NAME=" + weather, "",
                "[BENCHMARK]", "ACTIVE=0", "",
                "[WIND]", "SPEED_KMH_MIN=0", "SPEED_KMH_MAX=0", "DIRECTION_DEG=0", "",
                "[HEADER]", "VERSION=2", "__CM_FEATURE_SET=2", "",
                "[OPTIONS]", "USE_MPH=0", "",
                "[CAR_0]", "SETUP=", "SKIN=" + skin, "MODEL=-", "MODEL_CONFIG=", "BALLAST=0", "RESTRICTOR=0", "DRIVER_NAME=" + (was("CAR_0", "DRIVER_NAME") ?? Environment.UserName),
                "NATIONALITY=" + (was("CAR_0", "NATIONALITY") ?? "France"), "NATION_CODE=" + (was("CAR_0", "NATION_CODE") ?? "FRA"), "",
                "[SESSION_0]", "NAME=Practice", "TYPE=1", "DURATION_MINUTES=60", "SPAWN_SET=PIT", "" };
            return "acmanager://race/config?config=" + Uri.EscapeDataString(string.Join("\r\n", l));
        }

        // Paddock itself ------------------------------------------------------------------------------------

        /// <summary>The logs that tell what went wrong, in one file. Steam numbers, addresses and the account's name are blanked out.</summary>
        public static string Diagnose(string ac, string cm, string store) {
            var b = new StringBuilder();
            Action<string> head = t => b.Append("\r\n== ").Append(t).Append("\r\n");
            Action<string, int> tail = (f, n) => {
                var s = Ini.Load(f);
                b.Append("---- ").Append(f).Append("\r\n");
                if (s != null) { var l = Ini.Lines(s.Replace("\0", "")); b.Append(string.Join("\r\n", l.Skip(Math.Max(0, l.Length - n)).Select(x => x.Length > 600 ? x.Substring(0, 600) : x))).Append("\r\n"); }
            };
            b.Append("Paddock " + Version + ", " + DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss"));
            head("PC");
            b.Append(Environment.OSVersion.VersionString + ", build " + (Key(Registry.LocalMachine, @"SOFTWARE\Microsoft\Windows NT\CurrentVersion", "CurrentBuild") ?? "?") + ", " + Environment.ProcessorCount + " coeurs\r\n");
            for (var i = 0; i < 4; i++) {
                var gpu = @"SYSTEM\CurrentControlSet\Control\Class\{4d36e968-e325-11ce-bfc1-08002be10318}\000" + i;
                var n = Key(Registry.LocalMachine, gpu, "DriverDesc");
                if (n != null) b.Append("carte graphique : " + n + ", pilote " + Key(Registry.LocalMachine, gpu, "DriverVersion") + "\r\n");
            }
            b.Append("Visual C++ 32 bits : " + (Parts.Cpp ? "oui" : "NON") + ", DirectX 2010 : " + (Parts.DirectX(ac) ? "oui" : "NON") + "\r\n");
            head("PADDOCK"); tail(Path.Combine(store, "paddock.log"), 200);
            b.Append("mods : " + string.Join(", ", Disk.Names(Path.Combine(store, "mods"))) + "\r\n");
            head("JEU");
            var csp = ac == null ? null : Patch(ac);
            b.Append("dossier : " + ac + "\r\nCSP : " + (csp == null ? "absent" : csp.Name + " (" + csp.Build + ")") + "\r\nContent Manager : " + cm + (cm == null ? "" : " " + FileVersionInfo.GetVersionInfo(cm).FileVersion) + "\r\n");
            if (ac != null) foreach (var d in new[] { @"extension\weather", @"extension\weather-controllers", @"apps\lua", @"system\cfg\ppfilters" }) b.Append(d + " : " + string.Join(", ", Disk.Names(Path.Combine(ac, d))) + "\r\n");
            if (ac != null) foreach (var a in new[] { GameApp.Crash, GameApp.Hud }) b.Append((a == GameApp.Crash ? "Kaze Crash" : "Kaze HUD") + " installé : " + a.Installed(ac) + "\r\n");
            if (ac != null) { tail(Path.Combine(ac, @"apps\lua\KazeCrash\settings.ini"), 60); tail(Path.Combine(ac, @"apps\lua\KazeHUD\settings.ini"), 60); }
            var cfg = Cfg();
            if (cfg != null) {
                head("RÉGLAGES");
                tail(Path.Combine(cfg, "video.ini"), 120);
                foreach (var f in Disk.Names(Path.Combine(cfg, "extension")).Where(x => x.EndsWith(".ini"))) tail(Path.Combine(cfg, "extension", f), 80);
                tail(Path.Combine(cfg, Kaze.Settings.Replace('/', '\\')), 40);
                var race = Ini.Lines(Ini.Load(Path.Combine(cfg, "race.ini")) ?? "").Where(x => !Regex.IsMatch(x, "^(GUID|PASSWORD|SERVER_)", RegexOptions.IgnoreCase));
                b.Append("---- race.ini\r\n" + string.Join("\r\n", race.Take(90)) + "\r\n");
                head("JOURNAUX DU JEU");
                var logs = Path.Combine(Path.GetDirectoryName(cfg), "logs");
                foreach (var f in new[] { "log.txt", "errors.txt" }) tail(Path.Combine(logs, f), 120);
                var patch = Ini.Lines((Ini.Load(Path.Combine(logs, "custom_shaders_patch.log")) ?? "").Replace("\0", ""));
                b.Append("---- CSP, Kaze\r\n" + string.Join("\r\n", patch.Where(x => Regex.IsMatch(x, "kaze|failed to compile|shader.*error|error X\\d+", RegexOptions.IgnoreCase)).Take(200).Select(x => x.Length > 400 ? x.Substring(0, 400) : x)) + "\r\n");
                tail(Path.Combine(logs, "custom_shaders_patch.log"), 150);
                b.Append("plantages : " + string.Join(", ", Disk.Names(logs).Where(x => x.StartsWith("crash_")).OrderByDescending(x => x).Take(10)) + "\r\n");
            }
            var text = Regex.Replace(b.ToString(), "7656\\d{13}", "STEAMID");
            text = Regex.Replace(text, "[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\\.[A-Za-z]{2,}", "EMAIL");
            text = Regex.Replace(text, Regex.Escape(@"\Users\" + Environment.UserName), @"\Users\MOI", RegexOptions.IgnoreCase);
            var to = Path.Combine(Downloads(), "Paddock-diagnostic.txt");
            Disk.Save(to, text);
            return to;
        }

        static string Home { get { return Path.Combine(Env(Environment.SpecialFolder.LocalApplicationData), "Programs", "Paddock", "Paddock.exe"); } }

        /// <summary>Copies Paddock where programs live and adds it to the Start menu and the desktop.</summary>
        public static string Settle(string exe) {
            string to = Home, dir = Path.GetDirectoryName(to);
            if (!string.Equals(exe, to, StringComparison.OrdinalIgnoreCase)) Disk.Copy(exe, to);
            var shell = Activator.CreateInstance(Type.GetTypeFromProgID("WScript.Shell"));
            foreach (var place in new[] { Env(Environment.SpecialFolder.Programs), Env(Environment.SpecialFolder.DesktopDirectory) }) {
                var lnk = shell.GetType().InvokeMember("CreateShortcut", System.Reflection.BindingFlags.InvokeMethod, null, shell, new object[] { Path.Combine(place, "Paddock.lnk") });
                Action<string, string> set = (k, v) => lnk.GetType().InvokeMember(k, System.Reflection.BindingFlags.SetProperty, null, lnk, new object[] { v });
                set("TargetPath", to); set("WorkingDirectory", dir); set("Description", "Assetto Corsa : Garage, Kaze, crashs, HUD et mods");
                lnk.GetType().InvokeMember("Save", System.Reflection.BindingFlags.InvokeMethod, null, lnk, null);
            }
            return to;
        }
        public static bool Settled { get { return File.Exists(Home); } }

        /// <summary>A newer Paddock started from Downloads takes the place of the one in the Start menu.</summary>
        public static bool Renew(string exe) {
            if (!Settled || string.Equals(exe, Home, StringComparison.OrdinalIgnoreCase) || Disk.Same(Disk.Bytes(exe), Disk.Bytes(Home))) return false;
            System.Version mine, theirs;
            if (System.Version.TryParse(FileVersionInfo.GetVersionInfo(exe).FileVersion, out mine) && System.Version.TryParse(FileVersionInfo.GetVersionInfo(Home).FileVersion, out theirs) && mine < theirs) return false;
            Disk.Copy(exe, Home);
            return true;
        }
    }
}
