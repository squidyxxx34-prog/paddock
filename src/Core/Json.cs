using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;
using System.Text;

namespace Paddock {
    /// <summary>Just enough JSON: objects, lists, texts, numbers.</summary>
    public static class Json {
        public static object Parse(string s) {
            var i = 0;
            var v = Any(s, ref i);
            Blank(s, ref i);
            if (i < s.Length) throw new FormatException("JSON");
            return v;
        }
        public static object Try(string s) { try { return s == null ? null : Parse(s); } catch (FormatException) { return null; } }

        static void Blank(string s, ref int i) { while (i < s.Length && (char.IsWhiteSpace(s[i]) || s[i] == '\uFEFF')) i++; }
        static object Any(string s, ref int i) {
            Blank(s, ref i);
            if (i >= s.Length) throw new FormatException("JSON");
            var c = s[i];
            if (c == '{') {
                var o = new Dictionary<string, object>();
                i++; Blank(s, ref i);
                if (i < s.Length && s[i] == '}') { i++; return o; }
                while (true) {
                    Blank(s, ref i);
                    var k = Quoted(s, ref i);
                    Blank(s, ref i);
                    if (i >= s.Length || s[i++] != ':') throw new FormatException("JSON");
                    o[k] = Any(s, ref i);
                    Blank(s, ref i);
                    if (i >= s.Length) throw new FormatException("JSON");
                    if (s[i] == ',') { i++; continue; }
                    if (s[i++] == '}') return o;
                    throw new FormatException("JSON");
                }
            }
            if (c == '[') {
                var a = new List<object>();
                i++; Blank(s, ref i);
                if (i < s.Length && s[i] == ']') { i++; return a; }
                while (true) {
                    a.Add(Any(s, ref i));
                    Blank(s, ref i);
                    if (i >= s.Length) throw new FormatException("JSON");
                    if (s[i] == ',') { i++; continue; }
                    if (s[i++] == ']') return a;
                    throw new FormatException("JSON");
                }
            }
            if (c == '"') return Quoted(s, ref i);
            var from = i;
            while (i < s.Length && ",]} \t\r\n".IndexOf(s[i]) < 0) i++;
            var w = s.Substring(from, i - from);
            if (w == "true") return true;
            if (w == "false") return false;
            if (w == "null") return null;
            double d;
            if (double.TryParse(w, NumberStyles.Float, CultureInfo.InvariantCulture, out d)) return d;
            throw new FormatException("JSON");
        }
        static string Quoted(string s, ref int i) {
            if (i >= s.Length || s[i] != '"') throw new FormatException("JSON");
            var b = new StringBuilder();
            for (i++; i < s.Length; i++) {
                var c = s[i];
                if (c == '"') { i++; return b.ToString(); }
                if (c != '\\') { b.Append(c); continue; }
                if (++i >= s.Length) break;
                switch (s[i]) {
                    case 'n': b.Append('\n'); break;
                    case 'r': b.Append('\r'); break;
                    case 't': b.Append('\t'); break;
                    case 'b': b.Append('\b'); break;
                    case 'f': b.Append('\f'); break;
                    case 'u':
                        int u;
                        if (i + 4 >= s.Length || !int.TryParse(s.Substring(i + 1, 4), NumberStyles.HexNumber, CultureInfo.InvariantCulture, out u)) throw new FormatException("JSON");
                        b.Append((char)u); i += 4; break;
                    default: b.Append(s[i]); break;
                }
            }
            throw new FormatException("JSON");
        }

        public static string Write(object o) { var b = new StringBuilder(); Put(b, o); return b.ToString(); }
        static void Put(StringBuilder b, object o) {
            if (o == null) b.Append("null");
            else if (o is string) {
                b.Append('"');
                foreach (var c in (string)o) {
                    if (c == '"' || c == '\\') b.Append('\\').Append(c);
                    else if (c < 32) b.Append("\\u").Append(((int)c).ToString("x4"));
                    else b.Append(c);
                }
                b.Append('"');
            } else if (o is bool) b.Append((bool)o ? "true" : "false");
            else if (o is IDictionary<string, object>) {
                b.Append('{');
                var first = true;
                foreach (var kv in (IDictionary<string, object>)o) { if (!first) b.Append(','); first = false; Put(b, kv.Key); b.Append(':'); Put(b, kv.Value); }
                b.Append('}');
            } else if (o is System.Collections.IEnumerable) {
                b.Append('[');
                var first = true;
                foreach (var x in (System.Collections.IEnumerable)o) { if (!first) b.Append(','); first = false; Put(b, x); }
                b.Append(']');
            } else b.Append(Convert.ToDouble(o, CultureInfo.InvariantCulture).ToString("R", CultureInfo.InvariantCulture));
        }

        public static string Str(this IDictionary<string, object> o, string k) { object v; return o != null && o.TryGetValue(k, out v) ? v as string : null; }
        public static double? Num(this IDictionary<string, object> o, string k) { object v; return o != null && o.TryGetValue(k, out v) && v is double ? (double)v : (double?)null; }
        public static bool Yes(this IDictionary<string, object> o, string k) { object v; return o != null && o.TryGetValue(k, out v) && v is bool && (bool)v; }
        public static List<object> List(this IDictionary<string, object> o, string k) { object v; return o != null && o.TryGetValue(k, out v) ? v as List<object> ?? new List<object>() : new List<object>(); }
    }
}
