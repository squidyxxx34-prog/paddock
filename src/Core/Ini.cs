using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Text;

namespace Paddock {
    /// <summary>The game's .ini and .lut files, changed in place: comments, order and encoding stay as they were.</summary>
    public static class Ini {
        public static readonly Encoding Utf8 = new UTF8Encoding(false, true), Latin1 = Encoding.GetEncoding(28591);

        public sealed class Text { public string S; public Encoding E; }

        public static Text Read(string p) {
            var d = Disk.Bytes(p);
            if (d == null) return null;
            try { return new Text { S = Utf8.GetString(d), E = Utf8 }; } catch (DecoderFallbackException) { return new Text { S = Latin1.GetString(d), E = Latin1 }; }
        }
        public static string Load(string p) { return Read(p)?.S; }

        public static byte[] Encode(string s, Encoding e) {
            return e == Latin1 && s.Any(c => c > 255) ? Utf8.GetBytes(s) : (e ?? Utf8).GetBytes(s);
        }
        public static void Edit(string p, Func<string, string> f) {
            var t = Read(p);
            if (t != null) Disk.Save(p, Encode(f(t.S), t.E));
        }

        public static string Num(double v) {
            var s = v.ToString("F5", CultureInfo.InvariantCulture).TrimEnd('0');
            s = s.EndsWith(".") ? s.Substring(0, s.Length - 1) : s;
            return s == "-0" ? "0" : s;
        }
        public static double? Real(string s) {
            double v;
            return s != null && double.TryParse(s.Trim(), NumberStyles.Float, CultureInfo.InvariantCulture, out v) ? v : (double?)null;
        }

        public static string[] Lines(string s) { return s.Replace("\r\n", "\n").Split('\n'); }
        static string Head(string t) {
            int e;
            return t.StartsWith("[") && (e = t.IndexOf(']')) > 0 ? t.Substring(1, e - 1) : null;
        }

        public static string Value(string s, string section, string key) {
            var cur = "";
            foreach (var l in Lines(s)) {
                var t = l.Split(';')[0].Trim();
                var h = Head(t);
                if (h != null) { cur = h.ToUpperInvariant(); continue; }
                var kv = t.Split('=');
                if (kv.Length > 1 && cur == section && kv[0].Trim().ToUpperInvariant() == key) return kv[1].Trim();
            }
            return null;
        }
        public static double? Number(string s, string section, string key) { return Real(Value(s, section, key)); }
        public static List<string> Sections(string s) { return Lines(s).Select(l => Head(l.Trim())).Where(h => h != null).Select(h => h.ToUpperInvariant()).ToList(); }

        /// <summary>Multiplies the keys in every section the test accepts, keeping comments and everything else.</summary>
        public static string Scale(string s, Func<string, bool> section, string[] keys, double k) {
            var cur = "";
            return string.Join("\r\n", Lines(s).Select(l => {
                var parts = l.Split(';');
                var t = parts[0].Trim();
                var h = Head(t);
                if (h != null) { cur = h.ToUpperInvariant(); return l; }
                var kv = t.Split('=');
                double? v;
                if (kv.Length != 2 || !section(cur) || !keys.Contains(kv[0].Trim().ToUpperInvariant()) || (v = Real(kv[1])) == null) return l;
                return kv[0] + "=" + Num(v.Value * k) + (parts.Length > 1 ? " ;" + string.Join(";", parts.Skip(1)) : "");
            }));
        }
        /// <summary>Second column of a "x|y" table.</summary>
        public static string ScaleTable(string s, double k) {
            return string.Join("\r\n", Lines(s).Select(l => {
                var xy = l.Split(';')[0].Split('|');
                double? v;
                return xy.Length == 2 && (v = Real(xy[1])) != null ? xy[0] + "|" + Num(v.Value * k) : l;
            }));
        }
        /// <summary>Reads a "x|y" table at x.</summary>
        public static double? Table(string s, double x) {
            var p = Lines(s).Select(l => l.Split(';')[0].Split('|')).Where(a => a.Length == 2 && Real(a[0]) != null && Real(a[1]) != null)
                .Select(a => new[] { Real(a[0]).Value, Real(a[1]).Value }).OrderBy(a => a[0]).ToList();
            if (p.Count == 0) return null;
            if (x <= p[0][0]) return p[0][1];
            for (var i = 1; i < p.Count; i++) if (x <= p[i][0]) {
                double[] l = p[i - 1], r = p[i];
                return r[0] > l[0] ? l[1] + (r[1] - l[1]) * (x - l[0]) / (r[0] - l[0]) : r[1];
            }
            return p[p.Count - 1][1];
        }

        public static string Set(string text, string section, string key, string value) {
            var lines = Lines(text).ToList();
            var s = lines.FindIndex(l => l.Trim() == "[" + section + "]");
            if (s < 0) { lines.AddRange(new[] { "[" + section + "]", key + "=" + value, "" }); return string.Join("\r\n", lines); }
            int i = s + 1, last = s;
            for (; i < lines.Count && !lines[i].StartsWith("["); i++) {
                if (lines[i].Contains("=") && lines[i].Split('=')[0].Trim() == key) { lines[i] = key + "=" + value; return string.Join("\r\n", lines); }
                if (lines[i].Trim() != "") last = i;
            }
            lines.Insert(last + 1, key + "=" + value);
            return string.Join("\r\n", lines);
        }
        public static string Remove(string text, string section, string key) {
            var cur = "";
            return string.Join("\r\n", Lines(text).Where(l => {
                var t = l.Trim();
                cur = Head(t) ?? cur;
                return !(cur == section && t.Contains("=") && t.Split('=')[0].Trim() == key);
            }));
        }

        /// <summary>Settings of the game's cfg folder. A row is file, section, key, value; without a value the key goes away.</summary>
        public static void Write(string cfg, IEnumerable<string[]> rows) {
            foreach (var g in rows.GroupBy(r => r[0])) {
                var f = Path.Combine(cfg, g.Key.Replace('/', '\\'));
                var old = Read(f);
                var s = old?.S ?? "";
                var any = false;
                foreach (var r in g) {
                    if (old == null && !any && r.Length < 4) continue;
                    s = r.Length > 3 ? Set(s, r[1], r[2], r[3]) : Remove(s, r[1], r[2]);
                    any = true;
                }
                if (any && s != old?.S) Disk.Save(f, Encode(s, old?.E));
            }
        }
        public static string At(string cfg, string file, string section, string key) {
            var t = Load(Path.Combine(cfg, file.Replace('/', '\\')));
            return t == null ? null : Value(t, section, key);
        }
    }
}
