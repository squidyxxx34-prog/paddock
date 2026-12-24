using System;
using System.Collections.Generic;
using System.IO;
using System.IO.Compression;
using System.Linq;
using System.Net;
using System.Net.Http;
using System.Security.Cryptography;
using System.Threading;
using System.Threading.Tasks;

namespace Paddock {
    /// <summary>One mod of the library: a list of files, each with the address it comes from and its fingerprint.</summary>
    public sealed class Mod {
        public string Id, Cat, Name, By, Info, Repo, Commit, License;
        public string Need;      // a car of the game that lends its 3D model and sounds
        public string Use;       // "manette:<script>" or "filtre:<filter>"
        public List<Item> Files = new List<Item>();
        public sealed class Item { public string From, To, Sha; public long Size; }
        public long Size { get { return Files.Sum(f => f.Size); } }
    }
    /// <summary>A mod whose author only gives it on their own page, often behind a free account.</summary>
    public sealed class Page {
        public string Cat { get; set; }
        public string Name { get; set; }
        public string By { get; set; }
        public string Info { get; set; }
        public string Url { get; set; }
    }

    public sealed class Catalog {
        public List<Mod> Mods = new List<Mod>();
        public List<Page> Pages = new List<Page>();

        public static Catalog Load(string res) {
            var c = new Catalog();
            var o = Json.Try(Ini.Load(Path.Combine(res, "mods", "catalogue.json"))) as IDictionary<string, object>;
            foreach (var m in o.List("mods").Cast<IDictionary<string, object>>()) {
                var mod = new Mod { Id = m.Str("id"), Cat = m.Str("cat"), Name = m.Str("name"), By = m.Str("by"), Info = m.Str("info"), Repo = m.Str("repo"), Commit = m.Str("commit"), License = m.Str("license"), Need = m.Str("need"), Use = m.Str("use") };
                foreach (var f in m.List("files").Cast<List<object>>()) mod.Files.Add(new Mod.Item { From = (string)f[0], To = (string)f[1], Size = (long)(double)f[2], Sha = (string)f[3] });
                c.Mods.Add(mod);
            }
            foreach (var p in o.List("pages").Cast<IDictionary<string, object>>()) c.Pages.Add(new Page { Cat = p.Str("cat"), Name = p.Str("name"), By = p.Str("by"), Info = p.Str("info"), Url = p.Str("url") });
            return c;
        }
    }

    public static class Library {
        // What Paddock put in the game, to be able to take exactly that out again
        sealed class Receipt {
            public string Commit, Folder;
            public Dictionary<string, string> Files = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        }
        static string ReceiptPath(string id, string store) { return Path.Combine(store, "mods", id.Replace('/', '_') + ".json"); }
        static Receipt Read(string id, string store) {
            var o = Json.Try(Ini.Load(ReceiptPath(id, store))) as IDictionary<string, object>;
            if (o == null) return null;
            var r = new Receipt { Commit = o.Str("commit"), Folder = o.Str("folder") };
            object f;
            if (o.TryGetValue("files", out f) && f is IDictionary<string, object>) foreach (var kv in (IDictionary<string, object>)f) r.Files[kv.Key] = kv.Value as string;
            return r;
        }
        static void Write(Receipt r, string id, string store) {
            Disk.Save(ReceiptPath(id, store), Json.Write(new Dictionary<string, object> { { "commit", r.Commit }, { "folder", r.Folder }, { "files", r.Files.ToDictionary(kv => kv.Key, kv => (object)kv.Value) } }));
        }
        public static bool Installed(string id, string store) { return File.Exists(ReceiptPath(id, store)); }

        static readonly string[] Roots = { "apps", "content", "extension", "system" };
        public static bool Safe(string p) {
            var parts = (p ?? "").Split('/');
            return !string.IsNullOrEmpty(p) && p.IndexOfAny(new[] { '\\', ':', '*', '?', '"', '<', '>', '|' }) < 0 && !parts.Any(x => x == "" || x == "." || x == ".." || x.EndsWith(" ") || x.EndsWith("."))
                && parts.Length > 1 && Roots.Contains(parts[0].ToLowerInvariant());
        }
        static string At(string ac, string p) { return Path.Combine(ac, p.Replace('/', '\\')); }

        public static string Hash(string file) {
            using (var sha = SHA256.Create())
            using (var f = new FileStream(file, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete, 1 << 16)) return string.Concat(sha.ComputeHash(f).Select(b => b.ToString("x2")));
        }

        static readonly Lazy<HttpClient> http = new Lazy<HttpClient>(() => {
            ServicePointManager.SecurityProtocol |= SecurityProtocolType.Tls12;
            ServicePointManager.DefaultConnectionLimit = 16;
            var c = new HttpClient { Timeout = TimeSpan.FromMinutes(20) };
            c.DefaultRequestHeaders.UserAgent.ParseAdd("Paddock/" + Game.Version);
            return c;
        });
        public static async Task Download(string url, string to, CancellationToken stop, Action<long> got = null) {
            using (var r = await http.Value.GetAsync(url, HttpCompletionOption.ResponseHeadersRead, stop).ConfigureAwait(false)) {
                r.EnsureSuccessStatusCode();
                using (var from = await r.Content.ReadAsStreamAsync().ConfigureAwait(false))
                using (var f = new FileStream(to, FileMode.Create, FileAccess.Write, FileShare.None, 1 << 16, true)) {
                    var b = new byte[1 << 16];
                    int n;
                    while ((n = await from.ReadAsync(b, 0, b.Length, stop).ConfigureAwait(false)) > 0) { await f.WriteAsync(b, 0, n, stop).ConfigureAwait(false); got?.Invoke(n); }
                }
            }
        }

        /// <summary>Fetches every file into the folder, checks them all, and only then lets anything reach the game.</summary>
        public static async Task Fetch(Mod m, string dir, Action<double> progress, string root = "https://raw.githubusercontent.com") {
            Disk.Drop(dir);
            Directory.CreateDirectory(dir);
            var left = Enumerable.Range(0, m.Files.Count).ToList();
            long done = 0, total = Math.Max(1, m.Size);
            for (var attempt = 0; attempt < 4 && left.Count > 0; attempt++) {
                if (attempt > 0) await Task.Delay(attempt * 3000).ConfigureAwait(false);
                var bad = new System.Collections.Concurrent.ConcurrentBag<int>();
                using (var gate = new SemaphoreSlim(8)) {
                    await Task.WhenAll(left.Select(async i => {
                        await gate.WaitAsync().ConfigureAwait(false);
                        long here = 0;
                        try {
                            var f = m.Files[i];
                            var url = root + "/" + m.Repo + "/" + m.Commit + "/" + string.Join("/", f.From.Split('/').Select(Uri.EscapeDataString));
                            await Download(url, Path.Combine(dir, i.ToString()), CancellationToken.None, n => { here += n; progress?.Invoke(Math.Min(1, (double)Interlocked.Add(ref done, n) / total)); }).ConfigureAwait(false);
                            if (Hash(Path.Combine(dir, i.ToString())) == f.Sha) return;
                            bad.Add(i);
                        } catch (Exception e) when (e is HttpRequestException || e is IOException || e is TaskCanceledException || e is WebException) { bad.Add(i); }
                        finally { gate.Release(); }
                        Interlocked.Add(ref done, -here);
                    })).ConfigureAwait(false);
                }
                left = bad.OrderBy(i => i).ToList();
            }
            if (left.Count > 0) throw new Failure("Téléchargement incomplet (" + left.Count + " fichier(s), dont " + Path.GetFileName(m.Files[left[0]].To) + "). Rien n'a été installé, réessaie dans un moment.");
        }

        public static bool Donor(Mod m, string ac) { return m.Need == null || File.Exists(Path.Combine(ac, "content", "cars", m.Need, "driver_base_pos.knh")); }

        public static async Task Install(Mod m, string ac, string store, Func<Mod, string, Task> fetch) {
            if (!File.Exists(Path.Combine(ac, "acs.exe"))) throw new Failure("Assetto Corsa est introuvable.");
            if (m.Files.Count == 0 || !m.Files.All(f => Safe(f.To))) throw new Failure("Ce mod est mal décrit dans le catalogue.");
            if (!Donor(m, ac)) throw new Failure("Il te manque la voiture du jeu qui sert de base (" + m.Need + "). Elle vient d'un DLC.");
            var folder = m.Need == null ? null : string.Join("/", m.Files[0].To.Split('/').Take(3));
            var old = Read(m.Id, store);
            if (folder != null && old == null && Directory.Exists(At(ac, folder))) throw new Failure("Cette voiture est déjà dans ton jeu, installée autrement. Je n'y touche pas.");
            var tmp = Path.Combine(store, "telechargement", m.Id.Replace('/', '_'));
            try {
                await fetch(m, tmp).ConfigureAwait(false);
                if (folder != null) {
                    // Same steps as the author's own installer: copy the game's car, then its physics on top.
                    string work = At(ac, folder) + ".paddock", neu = Path.GetFileName(folder);
                    Disk.Drop(work);
                    try {
                        Disk.Copy(Path.Combine(ac, "content", "cars", m.Need), work);
                        Disk.Drop(Path.Combine(work, "data.acd"));
                        Disk.Drop(Path.Combine(work, "data"));
                        Sounds(ac, work, m.Need, neu);
                        for (var i = 0; i < m.Files.Count; i++) Disk.Copy(Path.Combine(tmp, i.ToString()), At(work, m.Files[i].To.Substring(folder.Length + 1)));
                        Disk.Swap(work, At(ac, folder));
                    } catch { Disk.Drop(work); throw; }
                    Write(new Receipt { Commit = m.Commit, Folder = folder }, m.Id, store);
                    return;
                }
                // A file that is already there and is not ours is kept aside, and comes back on removal.
                var r = old ?? new Receipt();
                r.Commit = m.Commit;
                try {
                    for (var i = 0; i < m.Files.Count; i++) {
                        var f = m.Files[i];
                        var dst = At(ac, f.To);
                        var now = File.Exists(dst) ? Hash(dst) : null;
                        if (now == f.Sha) { if (r.Files.ContainsKey(f.To)) r.Files[f.To] = f.Sha; continue; }   // identical and already there: not ours to remove
                        if (now != null && !r.Files.ContainsKey(f.To) && !File.Exists(dst + ".avant-paddock")) Disk.Copy(dst, dst + ".avant-paddock");
                        Disk.Copy(Path.Combine(tmp, i.ToString()), dst);
                        r.Files[f.To] = f.Sha;
                    }
                } finally { Write(r, m.Id, store); }   // even half done, what was put in can be taken out
            } finally { try { Disk.Drop(tmp); } catch (IOException) { } }
        }

        static void Sounds(string ac, string car, string old, string neu) {
            var sfx = Path.Combine(car, "sfx");
            if (File.Exists(Path.Combine(sfx, old + ".bank"))) Disk.Move(Path.Combine(sfx, old + ".bank"), Path.Combine(sfx, neu + ".bank"));
            var own = Path.Combine(sfx, "GUIDs.txt");
            if (File.Exists(own)) { Ini.Edit(own, s => Garage.Renamed(s, old, neu)); return; }
            var all = Ini.Load(Path.Combine(ac, "content", "sfx", "GUIDs.txt"));
            if (all == null) return;
            var mine = Ini.Lines(Garage.Renamed(all, old, neu)).Where(l => l.Contains("/" + neu) || l.Contains("grp_") || l.Contains("common") || l.Contains("bus:"));
            Disk.Save(own, string.Join("\r\n", mine));
        }

        /// <summary>Takes out what was put in. A file changed since then (settings, a picture) is left where it is.</summary>
        public static void Remove(string id, string ac, string store) {
            var r = Read(id, store);
            if (r == null) throw new Failure("Ce mod n'a pas été installé par Paddock.");
            if (!string.IsNullOrEmpty(r.Folder)) {
                if (!Safe(r.Folder) || !r.Folder.ToLowerInvariant().StartsWith("content/cars/") || r.Folder.Split('/').Length != 3) throw new Failure("Dossier inattendu.");
                Disk.Drop(At(ac, r.Folder));
            }
            var dirs = new HashSet<string>();
            foreach (var p in r.Files.Keys.Where(k => Safe(k) && File.Exists(At(ac, k)))) {
                var f = At(ac, p);
                if (Hash(f) != r.Files[p]) continue;
                Disk.Drop(f);
                if (File.Exists(f + ".avant-paddock")) Disk.Move(f + ".avant-paddock", f);
                for (var d = p.Substring(0, p.LastIndexOf('/')); d.Split('/').Length > 2; d = d.Substring(0, d.LastIndexOf('/'))) dirs.Add(d);
            }
            foreach (var d in dirs.OrderByDescending(x => x.Length)) if (Directory.Exists(At(ac, d)) && !Directory.EnumerateFileSystemEntries(At(ac, d)).Any()) Disk.Drop(At(ac, d));
            Disk.Drop(ReceiptPath(id, store));
        }

        /// <summary>From an archive's list of files, in lower case, with forward slashes.</summary>
        public static bool LooksLikeMod(string list) {
            return new[] { ".kn5", "ui_car.json", "ui_track.json", "apps/lua/", "apps/python/", "ppfilters/", "data.acd", "extension/" }.Any(list.Contains);
        }
        /// <summary>The names inside an archive, or null when it can't be opened here (7z and rar on Windows 10).</summary>
        public static string Contents(string archive) {
            if (archive.EndsWith(".zip", StringComparison.OrdinalIgnoreCase)) {
                try { using (var z = ZipFile.OpenRead(archive)) return string.Join("\n", z.Entries.Select(e => e.FullName)).Replace('\\', '/').ToLowerInvariant(); } catch (InvalidDataException) { return null; }
            }
            try {
                var tar = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.System), "tar.exe");
                if (!File.Exists(tar)) return null;
                using (var p = System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo(tar, "-tf \"" + archive + "\"") { UseShellExecute = false, CreateNoWindow = true, RedirectStandardOutput = true, RedirectStandardError = true })) {
                    p.ErrorDataReceived += (s, e) => { };
                    p.BeginErrorReadLine();
                    var o = p.StandardOutput.ReadToEnd();
                    p.WaitForExit();
                    return o.Trim() == "" ? null : o.Replace('\\', '/').ToLowerInvariant();
                }
            } catch (System.ComponentModel.Win32Exception) { return null; }
        }

        const string Pad = "extension/gamepad_fx.ini";
        /// <summary>Turns a controller script or an image filter on.</summary>
        public static void Enable(string use, string cfg) {
            var p = use.Split(':');
            if (p.Length != 2) return;
            if (p[0] == "manette") Ini.Write(cfg, new[] { new[] { Pad, "BASIC", "ENABLED", "1" }, new[] { Pad, "JOYPAD_ASSIST", "ENABLED", "1" }, new[] { Pad, "JOYPAD_ASSIST", "IMPLEMENTATION", p[1] } });
            if (p[0] == "filtre") Ini.Write(cfg, new[] { new[] { "video.ini", "POST_PROCESS", "ENABLED", "1" }, new[] { "video.ini", "POST_PROCESS", "FILTER", p[1] } });
        }
        /// <summary>Before removal: the game must not be left pointing at something that is gone.</summary>
        public static void Disable(string use, string cfg) {
            var p = use.Split(':');
            if (p.Length != 2) return;
            if (p[0] == "manette" && Ini.At(cfg, Pad, "JOYPAD_ASSIST", "IMPLEMENTATION") == p[1]) Ini.Write(cfg, new[] { new[] { Pad, "JOYPAD_ASSIST", "IMPLEMENTATION" } });
            if (p[0] == "filtre" && Ini.At(cfg, "video.ini", "POST_PROCESS", "FILTER") == p[1]) Ini.Write(cfg, new[] { new[] { "video.ini", "POST_PROCESS", "FILTER", Kaze.Active(cfg) ? "kaze" : "default" } });
        }
    }
}
