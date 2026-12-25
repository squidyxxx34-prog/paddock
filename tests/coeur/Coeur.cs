// Vérifie le cœur de Paddock, sans fenêtre, sur le mini jeu.
//   Coeur.exe [dossier de CSP]                               toutes les vérifications, dans un dossier temporaire
//   Coeur.exe poser <jeu> <cfg> <dossier de CSP> <acs.exe>   pose seulement le mini jeu, pour l'essai de bureau
using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Net;
using System.Net.Sockets;
using System.Security.Cryptography;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;
using Paddock;

static class Coeur {
    static int bad, good;
    static void Check(string what, bool ok, string more = null) {
        if (ok) good++; else bad++;
        Console.WriteLine((ok ? "  ok    " : "  RATÉ  ") + what + (ok || more == null ? "" : " : " + more));
    }
    static void Same(string what, object got, object want) { Check(what, Equals(got, want), "« " + got + " » au lieu de « " + want + " »"); }
    static string Fails(Action f) { try { f(); return null; } catch (Failure e) { return e.Message; } }

    /// <summary>L'empreinte d'un dossier entier : noms et contenus.</summary>
    static string Print(string dir) {
        using (var h = SHA256.Create()) {
            var l = Directory.Exists(dir) ? Directory.GetFiles(dir, "*", SearchOption.AllDirectories).OrderBy(x => x, StringComparer.Ordinal) : Enumerable.Empty<string>();
            return Convert.ToBase64String(h.ComputeHash(Encoding.UTF8.GetBytes(string.Join("\n", l.Select(f => f.Substring(dir.Length) + Convert.ToBase64String(h.ComputeHash(File.ReadAllBytes(f))))))));
        }
    }
    static bool Wait(Func<bool> f, int ms = 4000) { for (var t = 0; t < ms; t += 20) { try { if (f()) return true; } catch (IOException) { } Thread.Sleep(20); } return false; }

    static int Main(string[] a) {
        Console.SetOut(new StreamWriter(Console.OpenStandardOutput(), new UTF8Encoding(false)) { AutoFlush = true });
        if (a.Length == 5 && a[0] == "poser") { MiniJeu.Create(a[1], a[2], a[3], a[4]); return 0; }
        var top = Path.Combine(Path.GetTempPath(), "paddock-coeur-" + Guid.NewGuid().ToString("N").Substring(0, 8));
        string ac = Path.Combine(top, "jeu"), cfg = Path.Combine(top, "cfg"), store = Path.Combine(top, "etat"), res = Path.Combine(AppDomain.CurrentDomain.BaseDirectory, "res");
        for (var d = new DirectoryInfo(AppDomain.CurrentDomain.BaseDirectory); d != null && !Directory.Exists(res); d = d.Parent) res = Path.Combine(d.FullName, "assets", "res");
        try {
            MiniJeu.Create(ac, cfg, a.Length > 0 ? a[0] : null, null);
            Text(); Signed(top); Cars(ac); Permission(ac, cfg, Path.Combine(store, "circuit.json")); Mods(ac, cfg, store, res);
            if (a.Length > 0) { Look(ac, cfg, res); Apps(ac, res); }
        } catch (Exception e) { Check("arrêt imprévu", false, e.ToString()); }
        finally { try { Directory.Delete(top, true); } catch (IOException) { } }
        Console.WriteLine("\n" + good + " vérifications passées, " + bad + " ratées");
        return bad == 0 ? 0 : 1;
    }

    static void Text() {
        Console.WriteLine("Fichiers de réglages");
        var s = "[A]\r\nX=1 ; note\r\n\r\n[B]\r\nY=2\r\n";
        Same("lit une valeur suivie d'une note", Ini.Value(s, "A", "X"), "1");
        Same("change une valeur sans toucher au reste", Ini.Value(Ini.Set(s, "B", "Y", "3"), "A", "X") + Ini.Value(Ini.Set(s, "B", "Y", "3"), "B", "Y"), "13");
        Check("garde les fins de ligne de Windows", !Regex.IsMatch(Ini.Set(Ini.Set(s, "A", "Z", "4"), "C", "W", "5"), "(?<!\r)\n"));
        Same("ajoute une section qui manque", Ini.Value(Ini.Set(s, "C", "W", "5"), "C", "W"), "5");
        Same("écrit les nombres avec un point", Ini.Num(1178.5), "1178.5");
    }

    /// <summary>Ce que Paddock lance avec les droits de Windows doit venir de Microsoft, intact.</summary>
    static void Signed(string top) {
        var real = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles), "dotnet", "dotnet.exe");   // absent sous Wine
        if (!File.Exists(real)) return;
        Console.WriteLine("Signature de Microsoft");
        string copy = Path.Combine(top, "copie.exe"), plain = System.Reflection.Assembly.GetExecutingAssembly().Location;
        var d = File.ReadAllBytes(real); d[d.Length / 2] ^= 1;
        File.WriteAllBytes(copy, d);
        Check("reconnaît un programme de Microsoft", Parts.FromMicrosoft(real));
        Check("refuse le même avec un octet changé", !Parts.FromMicrosoft(copy));
        Check("refuse un programme sans signature", !Parts.FromMicrosoft(plain));
    }

    static void Cars(string ac) {
        Console.WriteLine("Garage");
        var l = Garage.List(ac);
        Same("trouve les voitures", string.Join(",", l.Select(c => c.Id).OrderBy(x => x, StringComparer.Ordinal)), "abimee,citroen_ds3,emballee");
        Same("lit un nom accentué", l.First(c => c.Id == "citroen_ds3").Name, "Citroën DS3 Racing");
        Same("repère une voiture encore emballée", l.First(c => c.Id == "emballee").State, CarState.Packed);
        string src = Path.Combine(ac, "content", "cars", "citroen_ds3"), was = Print(src), dst = src + "_pdk";
        var t = new Tune(130, 95, 108, 115, 110, 105);
        Garage.Build(ac, "citroen_ds3", t);
        Func<string, string> data = n => Ini.Load(Path.Combine(dst, "data", n));
        Same("poids", Ini.Number(data("car.ini"), "BASIC", "TOTALMASS"), 1178.0);
        Check("puissance", data("power.lut").Contains("4000|357.5"));
        Check("freins", Math.Abs(Ini.Number(data("brakes.ini"), "DATA", "MAX_TORQUE").Value - 2415) < 0.01);
        Check("adhérence", Math.Abs(Ini.Number(data("tyres.ini"), "FRONT", "DY_REF").Value - 1.3068) < 1e-4);
        Check("vitesse max", Math.Abs(Ini.Number(data("drivetrain.ini"), "GEARS", "FINAL").Value - 4.1 / 1.05) < 1e-4);
        Check("sons et modèle au nouveau nom", File.Exists(Path.Combine(dst, "sfx", "citroen_ds3_pdk.bank")) && File.Exists(Path.Combine(dst, "citroen_ds3_pdk.kn5")));
        var g = Ini.Load(Path.Combine(dst, "sfx", "GUIDs.txt"));
        Check("les sons d'une voiture au nom voisin restent les siens", g.Contains("cars/citroen_ds3_pdk/engine_ext") && g.Contains("cars/citroen_ds3_evo/engine_ext"));
        Same("nom de la copie", Garage.List(ac).First(c => c.Id == "citroen_ds3_pdk").Name, "Citroën DS3 Racing (Tune)");
        Same("retrouve le réglage", Garage.Saved(ac, "citroen_ds3").Power, 130.0);
        Same("rien à refaire", Garage.Refresh(ac), 0);
        Same("l'original n'a pas bougé", Print(src), was);
        Check("refuse une voiture incomplète, sans rien laisser derrière", Fails(() => Garage.Build(ac, "abimee", t)) != null && !Directory.GetDirectories(Path.Combine(ac, "content", "cars")).Any(d => d.EndsWith(".tmp")));
        Check("refuse une voiture emballée", Fails(() => Garage.Build(ac, "emballee", t)) != null);
        Garage.Discard(ac, "citroen_ds3");
        Check("supprime la copie, garde l'original", !Directory.Exists(dst) && Print(src) == was);
    }

    static void Permission(string ac, string cfg, string keep) {
        Console.WriteLine("Permission physique");
        Func<string, string> file = t => Path.Combine(ac, "content", "tracks", t, "data", "surfaces.ini");
        Func<string, bool> open = t => File.ReadAllText(file(t)).Contains("ALLOW_APPS=1");
        byte[] was = File.ReadAllBytes(file("magione"));
        Check("jamais en ligne, ni en replay", Solo.Target(ac, MiniJeu.Race("magione", "", true, false)) == null && Solo.Target(ac, MiniJeu.Race("magione", "", false, true)) == null);
        Check("jamais en dehors du dossier des circuits", Solo.Target(ac, MiniJeu.Race("../cars", "", false, false)) == null && Solo.Target(ac, MiniJeu.Race("magione", "../x", false, false)) == null);
        Check("trouve un tracé dans un sous-dossier", Solo.Target(ac, MiniJeu.Race("nord", "tourist", false, false)) != null);
        Check("donne la permission", Solo.Open(file("magione"), keep) && open("magione"));
        Check("rend le fichier à l'octet près", Solo.Close(keep) && File.ReadAllBytes(file("magione")).SequenceEqual(was));
        // En vrai : Content Manager écrit race.ini, Paddock réagit
        var app = Path.Combine(ac, "apps", "lua", "KazeCrash");
        Directory.CreateDirectory(app); File.WriteAllText(Path.Combine(app, "KazeCrash.lua"), "--"); File.WriteAllText(Path.Combine(app, "settings.ini"), "[CRASH]\r\nPHYS=1\r\n");
        var race = Path.Combine(cfg, "race.ini");
        Action<string, string, bool> start = (t, l, online) => { Thread.Sleep(60); File.WriteAllText(race, MiniJeu.Race(t, l, online, false)); };
        using (var solo = new Solo(ac, keep, () => race, s => { })) {
            Thread.Sleep(700);
            var clock = System.Diagnostics.Stopwatch.StartNew();
            start("montarnaud", "", false);
            var ok = Wait(() => open("montarnaud"));
            Check("réagit au départ d'une course solo (" + (clock.ElapsedMilliseconds - 60) + " ms)", ok);
            start("nord", "tourist", false);
            Check("passe d'un circuit à l'autre", Wait(() => File.ReadAllText(Path.Combine(ac, "content", "tracks", "nord", "tourist", "data", "surfaces.ini")).Contains("ALLOW_APPS=1") && !open("montarnaud")));
            start("magione", "", true);
            Check("rend tout au départ d'une course en ligne", Wait(() => !File.ReadAllText(Path.Combine(ac, "content", "tracks", "nord", "tourist", "data", "surfaces.ini")).Contains("ALLOW_APPS")) && !open("magione"));
            start("magione", "", false);
            Check("repart en solo", Wait(() => open("magione")));
        }
        Check("rend le circuit à la fermeture", File.ReadAllBytes(file("magione")).SequenceEqual(was) && !File.Exists(keep));
        Directory.Delete(app, true);
    }

    static void Mods(string ac, string cfg, string store, string res) {
        Console.WriteLine("Bibliothèque");
        var c = Catalog.Load(res);
        Check("lit le catalogue (" + c.Mods.Count + " mods, " + c.Pages.Count + " pages)", c.Mods.Count > 80 && c.Pages.Count > 30);
        var odd = c.Mods.SelectMany(m => m.Files).Where(f => !Library.Safe(f.To) || f.To.Split('/').Any(p => p.EndsWith(" ") || p.EndsWith(".") || Regex.IsMatch(p, @"[:*?""<>|]") || Regex.IsMatch(p, @"^(con|prn|aux|nul|com\d|lpt\d)(\.|$)", RegexOptions.IgnoreCase))).Select(f => f.To).ToArray();
        Check("chaque fichier va dans le jeu, sous un nom que Windows accepte", odd.Length == 0, string.Join(", ", odd.Take(3)));
        Check("refuse de sortir du dossier du jeu", !new[] { "content/../a", "/content/a", "C:/content", "content\\a", "windows/a", "" }.Any(Library.Safe));
        // Deux versions d'une même app, qui remplacent un fichier du jeu
        var from = new Dictionary<string, byte[]>();
        Func<string, string, Mod.Item> item = (to, text) => {
            var d = Encoding.UTF8.GetBytes(text); string sha;
            using (var h = SHA256.Create()) sha = BitConverter.ToString(h.ComputeHash(d)).Replace("-", "").ToLowerInvariant();
            from[sha] = d;
            return new Mod.Item { From = to, To = to, Size = d.Length, Sha = sha };
        };
        Func<string, string, Mod> make = (commit, text) => new Mod { Id = "essai/app", Cat = "Apps", Name = "Essai", Commit = commit, Files = { item("apps/python/essai/essai.py", text), item("apps/python/essai/lib/a.txt", "a"), item("system/cfg/ppfilters/autre.ini", "[X]\r\n" + commit) } };
        Func<Mod, string, Task> get = (m, d) => { Directory.CreateDirectory(d); for (var i = 0; i < m.Files.Count; i++) File.WriteAllBytes(Path.Combine(d, i.ToString()), from[m.Files[i].Sha]); return Task.FromResult(0); };
        var was = Print(ac);
        Library.Install(make("c1", "print(1)"), ac, store, get).GetAwaiter().GetResult();
        Library.Install(make("c2", "print(2)"), ac, store, get).GetAwaiter().GetResult();
        Check("installe puis met à jour", Library.Installed("essai/app", store) && File.ReadAllText(Path.Combine(ac, "apps", "python", "essai", "essai.py")) == "print(2)");
        Library.Remove("essai/app", ac, store);
        Check("retire tout et remet le fichier remplacé", Print(ac) == was && !Library.Installed("essai/app", store));
        // Le vrai téléchargement, depuis un petit serveur local qui abîme un fichier
        var spoil = 1;
        using (var web = new Web(path => { var d = from[make("c1", "print(1)").Files.First(f => path.EndsWith(f.From)).Sha]; return path.EndsWith("essai.py") && Interlocked.Decrement(ref spoil) >= 0 ? new byte[] { 1, 2, 3 } : d; })) {
            Func<Mod, string, Task> real = (m, d) => Library.Fetch(m, d, null, "http://127.0.0.1:" + web.Port);
            Library.Install(make("c1", "print(1)"), ac, store, real).GetAwaiter().GetResult();
            Check("redemande un fichier arrivé abîmé", File.ReadAllText(Path.Combine(ac, "apps", "python", "essai", "essai.py")) == "print(1)");
            Library.Remove("essai/app", ac, store);
            spoil = 1000;
            Check("refuse un mod toujours abîmé, sans rien changer au jeu", Fails(() => Library.Install(make("c1", "print(1)"), ac, store, real).GetAwaiter().GetResult()) != null && Print(ac) == was && !Library.Installed("essai/app", store));
        }
    }

    static void Look(string ac, string cfg, string res) {
        Console.WriteLine("Kaze, sur Custom Shaders Patch " + Game.Patch(ac)?.Name);
        var was = Directory.GetFiles(cfg, "*.ini", SearchOption.AllDirectories).ToDictionary(f => f, File.ReadAllText);
        Kaze.Install(ac, res);
        var style = Path.Combine(ac, "extension", "weather", "kaze");
        Check("s'installe par-dessus la météo de CSP", File.Exists(Path.Combine(style, "kaze.lua")) && File.ReadAllText(Path.Combine(style, "weather.lua")).Contains("require 'kaze'"));
        Check("crée ses deux filtres", File.Exists(Path.Combine(ac, "system", "cfg", "ppfilters", "kaze.ini")) && File.Exists(Path.Combine(ac, "system", "cfg", "ppfilters", "kaze-cinema.ini")));
        Check("rien à refaire", !Kaze.Refresh(ac, res));
        foreach (Kaze.Level l in Enum.GetValues(typeof(Kaze.Level))) {
            Kaze.Apply(l, cfg);
            Check("niveau " + Kaze.Names[l], Kaze.Active(cfg) && Ini.At(cfg, "video.ini", "POST_PROCESS", "FILTER") == (l == Kaze.Level.Cinema ? "kaze-cinema" : "kaze"));
        }
        Check("revient en arrière", Kaze.Restore(cfg) && !Kaze.Active(cfg) && !Kaze.CanRestore(cfg));
        Func<string, string> tidy = s => Regex.Replace(s, @"\s+", "\n").Trim();
        var off = was.Where(w => !tidy(File.ReadAllText(w.Key)).StartsWith(tidy(w.Value))).Select(w => Path.GetFileName(w.Key)).ToArray();
        Check("chaque réglage d'avant est revenu", off.Length == 0, string.Join(", ", off));
    }

    static void Apps(string ac, string res) {
        Console.WriteLine("Crashs et HUD");
        Check("s'installent", GameApp.Crash.Refresh(ac, res) && GameApp.Hud.Refresh(ac, res) && GameApp.Crash.Installed(ac) && GameApp.Hud.Installed(ac));
        GameApp.CrashOn(ac, res, 1.2);
        Same("force", GameApp.Crash.Get(ac, "FORCE"), "1.2");
        GameApp.Crash.Set(ac, "PHYS", "0");
        Same("réglage gardé", GameApp.Crash.Get(ac, "PHYS"), "0");
        GameApp.Crash.Remove(ac); GameApp.Hud.Remove(ac);
        Check("se retirent", !GameApp.Crash.Installed(ac) && !GameApp.Hud.Installed(ac));
    }
}

/// <summary>Un petit serveur web local.</summary>
sealed class Web : IDisposable {
    readonly TcpListener l = new TcpListener(IPAddress.Loopback, 0);
    public int Port { get { return ((IPEndPoint)l.LocalEndpoint).Port; } }
    public Web(Func<string, byte[]> serve) {
        l.Start();
        new Thread(() => {
            while (true) {
                TcpClient c;
                try { c = l.AcceptTcpClient(); } catch (Exception e) when (e is SocketException || e is ObjectDisposedException) { return; }
                ThreadPool.QueueUserWorkItem(_ => {
                    try {
                        using (c) using (var s = c.GetStream()) {
                            var r = new StreamReader(s);
                            var line = r.ReadLine();
                            while (!string.IsNullOrEmpty(r.ReadLine())) { }
                            var d = serve(Uri.UnescapeDataString(line.Split(' ')[1]));
                            var head = Encoding.ASCII.GetBytes("HTTP/1.1 200 OK\r\nContent-Length: " + d.Length + "\r\nConnection: close\r\n\r\n");
                            s.Write(head, 0, head.Length); s.Write(d, 0, d.Length);
                        }
                    } catch (IOException) { }
                });
            }
        }) { IsBackground = true }.Start();
    }
    public void Dispose() { l.Stop(); }
}
