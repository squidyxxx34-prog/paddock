using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text.RegularExpressions;

namespace Paddock {
    public sealed class Tune {
        public double Power = 100, Mass = 100, Grip = 100, Brakes = 100, Aero = 100, Speed = 100;
        public Tune() { }
        public Tune(double power, double mass, double grip, double brakes, double aero, double speed) { Power = power; Mass = mass; Grip = grip; Brakes = brakes; Aero = aero; Speed = speed; }

        public static readonly KeyValuePair<string, Tune>[] Presets = {
            new KeyValuePair<string, Tune>("Origine", new Tune()),
            new KeyValuePair<string, Tune>("Rue+", new Tune(130, 95, 108, 115, 110, 105)),
            new KeyValuePair<string, Tune>("Piste", new Tune(125, 85, 120, 135, 160, 100)),
            new KeyValuePair<string, Tune>("Autoroute", new Tune(200, 92, 118, 140, 130, 130)),
            new KeyValuePair<string, Tune>("Drift", new Tune(160, 92, 88, 110, 100, 92)),
        };

        public Dictionary<string, object> ToJson() {
            return new Dictionary<string, object> { { "power", Power }, { "mass", Mass }, { "grip", Grip }, { "brakes", Brakes }, { "aero", Aero }, { "speed", Speed } };
        }
        public static Tune FromJson(object o) {
            var d = o as IDictionary<string, object>;
            if (d == null || d.Num("power") == null) return null;
            Func<string, double> v = k => d.Num(k) ?? 100;
            return new Tune(v("power"), v("mass"), v("grip"), v("brakes"), v("aero"), v("speed"));
        }
    }

    public enum CarState { Ready, Packed, Tuned }

    public sealed class Car {
        public string Id { get; set; }
        public string Name { get; set; }
        public string Brand { get; set; }
        public CarState State { get; set; }
        public string Folder;
        public bool Twin;        // has a tuned copy
        public string Under { get { return State == CarState.Packed ? "À extraire" : !Twin ? Brand : Brand == "" ? "Tunée" : Brand + " · tunée"; } }
        public override string ToString() { return Name; }

        /// <summary>The picture Content Manager shows for the first skin.</summary>
        public string Preview {
            get {
                var skins = Path.Combine(Folder, "skins");
                foreach (var s in Disk.Names(skins).OrderBy(n => n, StringComparer.OrdinalIgnoreCase)) {
                    var p = Path.Combine(skins, s, "preview.jpg");
                    if (File.Exists(p)) return p;
                }
                return null;
            }
        }
    }

    /// <summary>Makes a tuned copy of a car, "&lt;id&gt;_pdk". The original is never written to.</summary>
    public static class Garage {
        public const string Suffix = "_pdk", Marker = "paddock-tune.json";
        const int Recipe = 2;   // raise it when Apply changes: copies made before are then remade by Refresh

        static string Cars(string ac) { return Path.Combine(ac, "content", "cars"); }

        public static List<Car> List(string ac) {
            var l = new List<Car>();
            foreach (var id in Disk.Names(Cars(ac))) {
                var d = Path.Combine(Cars(ac), id);
                bool packed = File.Exists(Path.Combine(d, "data.acd")), open = File.Exists(Path.Combine(d, "data", "car.ini"));
                if (!packed && !open) continue;
                var ui = Ini.Load(Path.Combine(d, "ui", "ui_car.json")) ?? "";
                l.Add(new Car {
                    Id = id, Folder = d, Name = Field(ui, "name") ?? id, Brand = Field(ui, "brand") ?? "",
                    State = File.Exists(Path.Combine(d, Marker)) ? CarState.Tuned : open ? CarState.Ready : CarState.Packed,
                    Twin = File.Exists(Path.Combine(Cars(ac), id + Suffix, Marker))
                });
            }
            return l.OrderBy(c => c.Name, StringComparer.CurrentCultureIgnoreCase).ToList();
        }

        // These files are written by hand by hundreds of people and are often not quite JSON: only the field is read
        static Regex Named(string key) { return new Regex("\"" + key + "\"\\s*:\\s*\"((?:[^\"\\\\]|\\\\.)*)"); }
        static string Field(string json, string key) {
            var m = Named(key).Match(json);
            if (!m.Success) return null;
            var s = Json.Try("\"" + m.Groups[1].Value.Replace("\n", " ").Replace("\r", "") + "\"") as string ?? m.Groups[1].Value;
            s = s.Trim();
            return s == "" ? null : s;
        }

        public static Tune Saved(string ac, string id) { return Tune.FromJson(Json.Try(Ini.Load(Path.Combine(Cars(ac), id + Suffix, Marker)))); }

        // A tuned car weighs several times more on its wheels at top speed than the original ever did: its tyres
        // flatten into the road and its nose goes down to the ground. The stiffness has to follow.

        struct Weights { public double Weight, Down; }
        static string Part(string data, string name) { return Ini.Load(Path.Combine(data, name)) ?? ""; }

        /// <summary>Weight and downforce, in newtons, at the highest speed the gearbox allows.</summary>
        static Weights Load(string data) {
            string tyres = Part(data, "tyres.ini"), gears = Part(data, "drivetrain.ini"), aero = Part(data, "aero.ini"), susp = Part(data, "suspensions.ini");
            var radius = Ini.Number(tyres, "REAR", "RADIUS") ?? 0.33;
            double top = Ini.Number(gears, "GEARS", "GEAR_" + (int)(Ini.Number(gears, "GEARS", "COUNT") ?? 6)) ?? 1, final = Ini.Number(gears, "GEARS", "FINAL") ?? 3.5;
            var rpm = Ini.Number(Part(data, "engine.ini"), "ENGINE_DATA", "LIMITER") ?? 0;
            var v = Math.Min(120, Math.Max(30, (rpm > 0 ? rpm : 8000) * 2 * Math.PI / 60 * radius / Math.Max(0.1, Math.Abs(top * final))));
            var centre = (Ini.Number(tyres, "FRONT", "RADIUS") ?? radius) - (Ini.Number(susp, "FRONT", "BASEY") ?? 0);
            var down = 0.0;
            foreach (var w in Ini.Sections(aero).Where(x => x.StartsWith("WING"))) {
                Func<string, double, double?> lut = (key, x) => {
                    var n = Ini.Value(aero, w, key);
                    return string.IsNullOrEmpty(n) ? null : Ini.Table(Part(data, Path.GetFileName(n)), x);
                };
                var cl = lut("LUT_AOA_CL", Ini.Number(aero, w, "ANGLE") ?? 0);
                if (cl == null) continue;
                var y = (Ini.Value(aero, w, "POSITION") ?? "").Split(',').Select(a => Ini.Real(a) ?? 0).ToArray();
                var near = lut("LUT_GH_CL", Math.Max(0.02, centre + (y.Length > 1 ? y[1] : 0) - 0.06)) ?? 1;
                down += 0.6 * v * v * cl.Value * near * (Ini.Number(aero, w, "CL_GAIN") ?? 1) * (Ini.Number(aero, w, "CHORD") ?? 1) * (Ini.Number(aero, w, "SPAN") ?? 1);
            }
            return new Weights { Weight = (Ini.Number(Part(data, "car.ini"), "BASIC", "TOTALMASS") ?? 1200) * 9.81, Down = Math.Max(0, down) };
        }

        /// <summary>Keeps the car at its height: firmer tyres, and packers that come in early and take the downforce.
        /// The springs, the bars and the first 15 mm of travel stay as they are, so it handles the same in town.</summary>
        static void Hold(string data, Weights before) {
            var now = Load(data);
            if (now.Down <= before.Down * 1.1) return;
            var r = Math.Min(2.4, Math.Max(1, (now.Weight + now.Down) / Math.Max(1, before.Weight + before.Down)));
            Func<string, bool> tyre = s => s == "FRONT" || s == "REAR" || s.StartsWith("FRONT_") || s.StartsWith("REAR_");
            Ini.Edit(Path.Combine(data, "tyres.ini"), s => Ini.Scale(Ini.Scale(s, tyre, new[] { "RATE" }, r), tyre, new[] { "DAMP" }, Math.Sqrt(r)));
            Ini.Edit(Path.Combine(data, "suspensions.ini"), s => {
                var front = Ini.Number(s, "BASIC", "CG_LOCATION") ?? 0.5;
                foreach (var axle in new[] { "FRONT", "REAR" }) {
                    var share = axle == "FRONT" ? front : 1 - front;
                    var k = Ini.Number(s, axle, "SPRING_RATE") ?? 0;
                    if (k <= 0 || (Ini.Number(s, "HEAVE_" + axle, "SPRING_RATE") ?? 0) > 0) continue;
                    var rest = (now.Weight * share / 2 - (Ini.Number(s, axle, "HUB_MASS") ?? 40) * 9.81) / k;
                    double free = 0.015, squeeze = 0.020, rate = (now.Down * share / 2 - k * (free + squeeze)) / squeeze;
                    if (rest <= 0 || rate <= 0) continue;
                    double range = Ini.Number(s, axle, "PACKER_RANGE") ?? 0, stop = Ini.Number(s, axle, "BUMP_STOP_RATE") ?? 0;
                    s = Ini.Set(s, axle, "PACKER_RANGE", Ini.Num(range > 0 ? Math.Min(range, rest + free) : rest + free));
                    s = Ini.Set(s, axle, "BUMP_STOP_RATE", Ini.Num(Math.Round(Math.Max(stop, rate), MidpointRounding.AwayFromZero)));
                }
                return s;
            });
        }

        public static void Apply(string data, Tune t) {
            var p = t.Power / 100;
            var before = Load(data);
            if (p != 1) {
                var eng = Ini.Load(Path.Combine(data, "engine.ini"));
                if (eng == null) throw new Failure("engine.ini est introuvable dans les données de cette voiture.");
                Ini.Edit(Path.Combine(data, Path.GetFileName(Ini.Value(eng, "HEADER", "POWER_CURVE") ?? "power.lut")), s => Ini.ScaleTable(s, p));
            }
            Ini.Edit(Path.Combine(data, "car.ini"), s => Ini.Scale(s, x => x == "BASIC", new[] { "TOTALMASS" }, t.Mass / 100));
            Ini.Edit(Path.Combine(data, "tyres.ini"), s => Ini.Scale(s, x => x.StartsWith("FRONT") || x.StartsWith("REAR"), new[] { "DX_REF", "DY_REF", "DX0", "DY0" }, t.Grip / 100));
            Ini.Edit(Path.Combine(data, "brakes.ini"), s => Ini.Scale(s, x => true, new[] { "MAX_TORQUE" }, t.Brakes / 100));
            Ini.Edit(Path.Combine(data, "aero.ini"), s => Ini.Scale(s, x => x.StartsWith("WING"), new[] { "CL_GAIN" }, t.Aero / 100));
            if (t.Speed != 100) {   // a longer final drive is a smaller ratio
                var k = 100 / t.Speed;
                Ini.Edit(Path.Combine(data, "drivetrain.ini"), s => Ini.Scale(s, x => x == "GEARS", new[] { "FINAL" }, k));
                var setup = Ini.Load(Path.Combine(data, "setup.ini"));
                var rto = setup == null ? null : Ini.Value(setup, "FINAL_GEAR_RATIO", "RATIOS");
                if (!string.IsNullOrEmpty(rto)) Ini.Edit(Path.Combine(data, Path.GetFileName(rto)), s => Ini.ScaleTable(s, k));
            }
            Hold(data, before);
        }

        /// <summary>The marker keeps the tune, and which version of Apply made the copy.</summary>
        static void Mark(string car, Tune t) {
            var o = t.ToJson();
            o["recipe"] = Recipe;
            Disk.Save(Path.Combine(car, Marker), Json.Write(o));
        }

        /// <summary>Remakes the data of the copies an older Paddock made. Their skins and everything else are left alone.</summary>
        public static int Refresh(string ac) {
            var n = 0;
            foreach (var name in Disk.Names(Cars(ac)).Where(x => x.EndsWith(Suffix))) {
                string car = Path.Combine(Cars(ac), name), src = Path.Combine(Cars(ac), name.Substring(0, name.Length - Suffix.Length), "data"), tmp = Path.Combine(car, "data.tmp");
                var note = Json.Try(Ini.Load(Path.Combine(car, Marker))) as IDictionary<string, object>;
                var t = Tune.FromJson(note);
                if (t == null || !File.Exists(Path.Combine(src, "car.ini")) || (note.Num("recipe") ?? 1) >= Recipe) continue;
                Disk.Drop(tmp);
                Disk.Copy(src, tmp);
                Apply(tmp, t);
                Disk.Swap(tmp, Path.Combine(car, "data"));
                Mark(car, t);
                n++;
            }
            return n;
        }

        /// <summary>Returns the new car's id.</summary>
        public static string Build(string ac, string id, Tune t) {
            string neu = id + Suffix, src = Path.Combine(Cars(ac), id), dst = Path.Combine(Cars(ac), neu), tmp = dst + ".tmp";
            if (id.EndsWith(Suffix) || !File.Exists(Path.Combine(src, "data", "car.ini"))) throw new Failure("Déballe d'abord les données de cette voiture dans Content Manager.");
            if (Directory.Exists(dst) && !File.Exists(Path.Combine(dst, Marker))) throw new Failure("Le dossier " + neu + " existe déjà et ne vient pas de Paddock.");
            Disk.Drop(tmp);
            try {
                Disk.Copy(src, tmp);
                Disk.Drop(Path.Combine(tmp, "data.acd"));   // the copy's: the game would read it instead
                Apply(Path.Combine(tmp, "data"), t);
                // Sounds and the default model are looked up by the car's folder name.
                foreach (var ext in new[] { ".bank", ".kn5" }) {
                    var sub = ext == ".bank" ? Path.Combine(tmp, "sfx") : tmp;
                    if (!File.Exists(Path.Combine(sub, id + ext))) continue;
                    if (ext == ".kn5" && Part(Path.Combine(tmp, "data"), "lods.ini").ToLowerInvariant().Contains(id.ToLowerInvariant() + ".kn5")) continue;
                    Disk.Move(Path.Combine(sub, id + ext), Path.Combine(sub, neu + ext));
                }
                Ini.Edit(Path.Combine(tmp, "sfx", "GUIDs.txt"), s => Renamed(s, id, neu));
                Ini.Edit(Path.Combine(tmp, "ui", "ui_car.json"), s => {
                    var m = Named("name").Match(s);
                    return m.Success ? s.Insert(m.Index + m.Length, " (Tune)") : s;
                });
                Mark(tmp, t);
                foreach (var k in new[] { "loaded", "mods" }) {   // CSP's own config for the car, also found by name
                    var c = Path.Combine(ac, "extension", "config", "cars", k);
                    if (File.Exists(Path.Combine(c, id + ".ini")) && !File.Exists(Path.Combine(c, neu + ".ini"))) Disk.Copy(Path.Combine(c, id + ".ini"), Path.Combine(c, neu + ".ini"));
                }
                Disk.Swap(tmp, dst);
            } catch { Disk.Drop(tmp); throw; }
            return neu;
        }

        /// <summary>Throws the tuned copy away: on a PC it takes as much room as the car. The original is not concerned.</summary>
        public static void Discard(string ac, string id) {
            string neu = id + Suffix, dst = Path.Combine(Cars(ac), neu);
            if (!File.Exists(Path.Combine(dst, Marker))) throw new Failure("Cette voiture n'a pas de copie tunée.");
            foreach (var k in new[] { "loaded", "mods" }) {
                string c = Path.Combine(ac, "extension", "config", "cars", k), from = Path.Combine(c, id + ".ini"), copy = Path.Combine(c, neu + ".ini");
                if (File.Exists(from) && File.Exists(copy) && Disk.Same(Disk.Bytes(from), Disk.Bytes(copy))) Disk.Drop(copy);
            }
            Disk.Drop(dst);
        }

        /// <summary>The game finds a car's sounds by its folder name, written in the middle of each line.</summary>
        public static string Renamed(string s, string old, string neu) {
            return Regex.Replace(s, "(?<=/)" + Regex.Escape(old) + "(?=[/\\s]|$)", neu.Replace("$", "$$"), RegexOptions.IgnoreCase | RegexOptions.CultureInvariant);
        }
    }
}
