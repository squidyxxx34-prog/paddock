using System;
using System.IO;
using System.Linq;
using System.Text;
using System.Threading;

namespace Paddock {
    /// <summary>What Paddock says to the person when something can't be done. Any other exception is a bug or the disk.</summary>
    public sealed class Failure : Exception { public Failure(string text) : base(text) { } }

    /// <summary>Files, the Windows way: another program may be reading them, the antivirus may be holding them.</summary>
    public static class Disk {
        public static byte[] Bytes(string p) {
            for (var i = 0; ; i++) {
                try {
                    if (!File.Exists(p)) return null;
                    using (var f = new FileStream(p, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete)) {
                        var d = new byte[f.Length];
                        int at = 0, n;
                        while (at < d.Length && (n = f.Read(d, at, d.Length - at)) > 0) at += n;
                        if (at < d.Length) Array.Resize(ref d, at);
                        return d;
                    }
                } catch (IOException) when (i < 8) { Thread.Sleep(25); }
            }
        }

        /// <summary>Written aside, then swapped in: the game never sees half a file.</summary>
        public static void Save(string p, byte[] d) {
            Directory.CreateDirectory(Path.GetDirectoryName(p));
            var tmp = p + ".paddock-tmp";
            Loosen(tmp);
            File.WriteAllBytes(tmp, d);
            try {
                if (File.Exists(p)) { Loosen(p); Patient(() => File.Replace(tmp, p, null, true)); }
                else Patient(() => File.Move(tmp, p));
            } catch (Exception e) when (e is IOException || e is PlatformNotSupportedException || e is UnauthorizedAccessException) {
                // Held open by someone: write over it instead
                Patient(() => File.WriteAllBytes(p, d));
                try { File.Delete(tmp); } catch (IOException) { }
            }
        }
        public static void Save(string p, string s) { Save(p, new UTF8Encoding(false).GetBytes(s)); }

        static void Loosen(string p) {
            if (File.Exists(p) && (File.GetAttributes(p) & FileAttributes.ReadOnly) != 0) File.SetAttributes(p, FileAttributes.Normal);
        }

        /// <summary>The antivirus and Content Manager look at new files the moment they appear. Give them time.</summary>
        static void Patient(Action a) {
            for (var i = 0; ; i++) {
                try { a(); return; }
                catch (Exception e) when (i < 12 && (e is IOException || e is UnauthorizedAccessException) && !(e is FileNotFoundException || e is DirectoryNotFoundException)) { Thread.Sleep(40 + 30 * i); }
            }
        }

        public static void Copy(string from, string to) {
            if (File.Exists(from)) {
                Directory.CreateDirectory(Path.GetDirectoryName(to));
                Loosen(to);
                Patient(() => File.Copy(from, to, true));
                Loosen(to);
                return;
            }
            Directory.CreateDirectory(to);
            foreach (var d in Directory.GetDirectories(from)) Copy(d, Path.Combine(to, Path.GetFileName(d)));
            foreach (var f in Directory.GetFiles(from)) Copy(f, Path.Combine(to, Path.GetFileName(f)));
        }

        public static bool Exists(string p) { return File.Exists(p) || Directory.Exists(p); }

        public static void Drop(string p) {
            if (File.Exists(p)) { Loosen(p); Patient(() => File.Delete(p)); return; }
            if (!Directory.Exists(p)) return;
            if ((File.GetAttributes(p) & FileAttributes.ReparsePoint) != 0) { Patient(() => Directory.Delete(p)); return; }   // a link: never what is behind it
            foreach (var f in Directory.GetFiles(p)) Drop(f);
            foreach (var d in Directory.GetDirectories(p)) Drop(d);
            Patient(() => { if (Directory.Exists(p)) Directory.Delete(p); });
        }

        public static void Move(string a, string b) {
            if (File.Exists(a)) Patient(() => File.Move(a, b)); else Patient(() => Directory.Move(a, b));
        }

        /// <summary>Puts a finished folder in the place of the old one. If the old one can't go (the game has it open), it stays whole.</summary>
        public static void Swap(string tmp, string dst) {
            if (!Directory.Exists(dst)) { Move(tmp, dst); return; }
            var old = dst + ".paddock-old";
            Drop(old);
            try { Move(dst, old); }
            catch (Exception e) when (e is IOException || e is UnauthorizedAccessException) { Drop(tmp); throw new Failure("Un fichier est utilisé par le jeu ou Content Manager. Ferme-les, puis réessaie."); }
            try { Move(tmp, dst); } catch { Move(old, dst); throw; }
            try { Drop(old); } catch (Exception e) when (e is IOException || e is UnauthorizedAccessException) { }
        }

        public static DateTime Date(string p) {
            try { return p != null && File.Exists(p) ? File.GetLastWriteTimeUtc(p) : DateTime.MinValue; } catch (IOException) { return DateTime.MinValue; }
        }
        public static bool Same(byte[] a, byte[] b) {
            if (a == null || b == null || a.Length != b.Length) return false;
            for (var i = 0; i < a.Length; i++) if (a[i] != b[i]) return false;
            return true;
        }
        /// <summary>The path the way Windows shows it: Steam notes it in lower case.</summary>
        public static string Proper(string p) {
            try {
                var d = new DirectoryInfo(p);
                if (d.Parent == null) return d.Name.ToUpperInvariant();
                var hit = d.Parent.GetFileSystemInfos(d.Name).FirstOrDefault();
                return Path.Combine(Proper(d.Parent.FullName), hit == null ? d.Name : hit.Name);
            } catch (Exception e) when (e is IOException || e is UnauthorizedAccessException || e is ArgumentException || e is System.Security.SecurityException) { return p; }
        }
        public static string[] Names(string dir) {
            try {
                if (!Directory.Exists(dir)) return new string[0];
                var l = Directory.GetFileSystemEntries(dir);
                for (var i = 0; i < l.Length; i++) l[i] = Path.GetFileName(l[i]);
                return l;
            } catch (Exception e) when (e is IOException || e is UnauthorizedAccessException) { return new string[0]; }
        }
    }
}
