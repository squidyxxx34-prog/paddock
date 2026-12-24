using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;

namespace Paddock {
    /// <summary>Kaze, Paddock's own look: a weather style with its own film pipeline, a filter for the lens, five levels.</summary>
    public static class Kaze {
        public enum Level { Light, Balanced, Ultra, Max, Cinema }
        public static readonly Dictionary<Level, string> Names = new Dictionary<Level, string> {
            { Level.Light, "Léger" }, { Level.Balanced, "Équilibré" }, { Level.Ultra, "Ultra" }, { Level.Max, "Max" }, { Level.Cinema, "Cinéma" }
        };
        public const string Settings = "extension/state/lua/wfx_impl/kaze__settings.ini";
        const string Weather = "extension/weather_fx.ini", Extra = "extension/extra_fx.ini";
        const string Before = "avant-kaze.json";

        static string Folder(string ac) { return Path.Combine(ac, "extension", "weather", "kaze"); }
        public static bool Installed(string ac) { return File.Exists(Path.Combine(Folder(ac), "weather.lua")); }

        /// <summary>Builds the style over the CSP weather already installed, so nothing of CSP travels with Paddock.</summary>
        public static void Install(string ac, string res) {
            string bas = Path.Combine(ac, "extension", "weather", "base"), dst = Folder(ac), tmp = dst + ".tmp";
            var main = Ini.Load(Path.Combine(bas, "weather.lua"));
            if (main == null) throw new Failure("Installe d'abord Custom Shaders Patch dans Content Manager.");
            // Everything Kaze takes hold of has to be there: with one name missing the whole weather would stop
            var src = main + string.Concat(Disk.Names(Path.Combine(bas, "src")).Where(n => n.EndsWith(".lua")).Select(n => Ini.Load(Path.Combine(bas, "src", n))));
            foreach (var name in new[] { "GammaFixBrightnessOffset", "BrightnessMultApplied", "RecentlyJumped", "function InitializeConsts", "function ApplyFog", "function ApplySky", "function UpdateCloudMaterials", "function SetLightPollution", "LightPollutionValue" })
                if (!src.Contains(name)) throw new Failure("Ta version de Custom Shaders Patch est trop ancienne pour Kaze. Installe la " + Game.CspName + " (bouton sur l'accueil).");
            Disk.Drop(tmp);
            Disk.Copy(bas, tmp);
            foreach (var n in new[] { "kaze.lua", "manifest.ini" }) {
                var d = Disk.Bytes(Path.Combine(res, "kaze", n));
                if (d == null) throw new Failure("Fichier manquant dans Paddock : " + n);
                Disk.Save(Path.Combine(tmp, n), d);
            }
            // The step that readies the linear picture for the filter: Kaze's film takes its place
            var step = Path.Combine(tmp, "src", "render_linear.lua");
            if (File.Exists(step)) Disk.Save(step, "-- Remplacé par la pellicule de Kaze, dans kaze.lua\n");
            Disk.Save(Path.Combine(tmp, "weather.lua"), main + "\n\nrequire 'kaze'\n");
            var knobs = string.Join("\n", "[KAZE]", "; Kaze",
                "FOG=0.5 ; Fog in foggy weather; from 0 to 1, perc.",
                "HAZE=0.25 ; Haze in clear weather; from 0 to 1, perc.",
                "SUN=1 ; Sun strength; from 0.5 to 1.5, perc.",
                "COLOR=1 ; Mood of the colours; from 0 to 2, perc.",
                "CINEMA=0 ; Film look; 1 or 0",
                "QUALITY=2 ; Contact shadows; from 0 to 3",
                "FILM=1 ; Own film pipeline; 1 or 0");
            Disk.Save(Path.Combine(tmp, "settings.ini"), knobs + "\n\n" + (Ini.Load(Path.Combine(tmp, "settings.ini")) ?? ""));
            Disk.Swap(tmp, dst);

            var filters = Path.Combine(ac, "system", "cfg", "ppfilters");
            var f = Ini.Load(Path.Combine(filters, "default.ini"));
            if (f == null) throw new Failure("Le filtre d'image par défaut du jeu est introuvable.");
            Func<string, bool> glare = s => s == "GLARE";
            f = Ini.Scale(f, s => s == "AUTO_EXPOSURE", new[] { "MAX" }, 1.25);   // eyes open wider at night
            f = Ini.Scale(f, glare, new[] { "SHAPE_GHOST_LUMINANCE" }, 0.3);
            f = Ini.Scale(f, glare, new[] { "SHAPE_STAR_LUMINANCE" }, 0.45);
            f = Ini.Scale(f, glare, new[] { "SHAPE_BLOOM_LUMINANCE" }, 0.7);
            f = Ini.Set(f, "CHROMATIC_ABERRATION", "LATERAL_DISPERSION", "0.0012,0.0012");
            f = Ini.Set(f, "VIGNETTING", "STRENGTH", "0");
            f = Ini.Set(f, "COLOR", "SATURATION", "1");
            Disk.Save(Path.Combine(filters, "kaze.ini"), f);
            Disk.Save(Path.Combine(filters, "kaze-cinema.ini"), Lens(f));
        }

        /// <summary>The lens of the film look: stretched flares, a little fringing. Kaze's film darkens the corners itself.</summary>
        static string Lens(string f) {
            Func<string, bool> glare = s => s == "GLARE";
            f = Ini.Scale(f, glare, new[] { "SHAPE_STAR_LUMINANCE" }, 1.8);
            f = Ini.Scale(f, glare, new[] { "SHAPE_GHOST_LUMINANCE" }, 1.6);
            f = Ini.Scale(f, glare, new[] { "SHAPE_BLOOM_LUMINANCE" }, 1.25);
            if (Ini.Value(f, "GLARE", "ANAMORPHIC") != null) f = Ini.Set(f, "GLARE", "ANAMORPHIC", "1");
            f = Ini.Set(f, "VIGNETTING", "STRENGTH", "0");
            return Ini.Set(f, "CHROMATIC_ABERRATION", "LATERAL_DISPERSION", "0.0022,0.0022");
        }

        /// <summary>Brings an installed Kaze up to date with this Paddock, or with a CSP updated since.</summary>
        public static bool Refresh(string ac, string res) {
            if (!Installed(ac)) return false;
            byte[] mine = Disk.Bytes(Path.Combine(res, "kaze", "kaze.lua")), there = Disk.Bytes(Path.Combine(Folder(ac), "kaze.lua"));
            var main = Ini.Load(Path.Combine(ac, "extension", "weather", "base", "weather.lua"));
            if (mine == null || main == null || Disk.Same(mine, there) && Ini.Load(Path.Combine(Folder(ac), "weather.lua")).StartsWith(main, StringComparison.Ordinal)) return false;
            Install(ac, res);
            return true;
        }

        /// <summary>Every level sets the same keys, so going from one to another leaves nothing behind.</summary>
        static List<string[]> Values(Level l) {
            Func<string, string, string, string, string> p = (light, mid, ultra, max) => l == Level.Light ? light : l == Level.Max ? max : l == Level.Ultra ? ultra : mid;
            var film = l == Level.Cinema;
            return new List<string[]> {
                new[] { Weather, "BASIC", "ENABLED", "1" }, new[] { Weather, "BASIC", "IMPLEMENTATION", "kaze" },
                new[] { Weather, "BASIC", "CONTROLLER", "base" },   // Pure and Sol bring controllers made for their own styles
                new[] { Settings, "LINEAR_COLOR_SPACE", "ENABLED", "1" }, new[] { Settings, "KAZE", "FILM", "1" },
                new[] { Settings, "KAZE", "QUALITY", p("0", "1", "2", "3") }, new[] { Settings, "KAZE", "CINEMA", film ? "1" : "0" },
                new[] { Settings, "POSTPROCESSING", "LIGHTWEIGHT_REPLACEMENT", "0" },   // it would paint over the film
                new[] { "video.ini", "POST_PROCESS", "ENABLED", "1" }, new[] { "video.ini", "POST_PROCESS", "FILTER", film ? "kaze-cinema" : "kaze" },
                new[] { "video.ini", "EFFECTS", "MOTION_BLUR", "0" },                   // the game's own blur switches every CSP effect off
                new[] { "video.ini", "CUBEMAP", "FACES_PER_FRAME", p("1", "1", "2", "3") },
                new[] { "video.ini", "VIDEO", "ANISOTROPIC", "16" }, new[] { "video.ini", "VIDEO", "SHADOW_MAP_SIZE", p("2048", "2048", "4096", "4096") },
                new[] { Extra, "BASIC", "ENABLED", p("0", "1", "1", "1") }, new[] { Extra, "TAA", "ENABLED", "1" },
                new[] { Extra, "TAA", "HISTORY_SHARPEN", "0.1" }, new[] { Extra, "TAA", "EXTRA_SHARPEN_PASS", "0" },   // sharpening brings out grain
                new[] { Extra, "MOTION_BLUR", "ENABLED", film ? "1" : "0" }, new[] { Extra, "MOTION_BLUR", "MULT", "0.5" }, new[] { Extra, "MOTION_BLUR", "QUALITY_2", "2" },
                new[] { Extra, "SSLR", "ENABLED", "1" }, new[] { Extra, "SSLR", "TRACING_QUALITY3", "3" },
                new[] { Extra, "SSLR", "SCALE", p("0.5", "0.5", "0.5", "1") }, new[] { Extra, "SSLR", "STEPS_SIMPLE", p("24", "32", "40", "64") },
                new[] { Extra, "ASSAO", "ENABLED", "0" }, new[] { Extra, "HBAO", "ENABLED", "0" }, new[] { Extra, "SSAO", "ENABLED2", "0" },   // Kaze has its own
                new[] { Extra, "VOLUMETRIC_LIGHTS", "ENABLED", "1" }, new[] { Extra, "VOLUMETRIC_LIGHTS", "SCALE", film ? "0.25" : p("0.12", "0.16", "0.25", "0.32") },
                new[] { Extra, "VOLUMETRIC_LIGHTS", "INTENSITY_MULT", film ? "1.5" : "1.1" },
                new[] { "extension/lighting_fx.ini", "SHADOWS", "ENABLED", p("0", film ? "1" : "0", "1", "1") },
                new[] { "extension/grass_fx.ini", "BASIC", "QUALITY", p("2", "2", "3", "4") },
            };
        }

        /// <summary>True when Kaze is what the game will use.</summary>
        public static bool Active(string cfg) { return cfg != null && Ini.At(cfg, Weather, "BASIC", "IMPLEMENTATION") == "kaze" && Ini.At(cfg, Weather, "BASIC", "ENABLED") != "0"; }

        public static void Apply(Level l, string cfg) {
            var rows = Values(l);
            // The settings to go back to: each key is noted once, the first time Kaze touches it.
            var before = Saved(cfg) ?? new List<string[]>();
            foreach (var r in rows.Where(r => !before.Any(b => b[0] == r[0] && b[1] == r[1] && b[2] == r[2]))) {
                var v = Ini.At(cfg, r[0], r[1], r[2]);
                before.Add(v == null ? new[] { r[0], r[1], r[2] } : new[] { r[0], r[1], r[2], v });
            }
            Disk.Save(Path.Combine(cfg, Before), Json.Write(before));
            Ini.Write(cfg, rows);
        }

        static List<string[]> Saved(string cfg) {
            var l = Json.Try(Ini.Load(Path.Combine(cfg, Before))) as List<object>;
            return l?.Select(r => ((List<object>)r).Select(x => x as string ?? "").ToArray()).Where(r => r.Length > 2).ToList();
        }
        public static bool CanRestore(string cfg) { return cfg != null && File.Exists(Path.Combine(cfg, Before)); }

        /// <summary>Everything back to what it was before Kaze: Pure, Sol, or nothing at all.</summary>
        public static bool Restore(string cfg) {
            var l = Saved(cfg);
            if (l == null) return false;
            Ini.Write(cfg, l);
            Disk.Drop(Path.Combine(cfg, Before));
            return true;
        }

        // Other looks -------------------------------------------------------------------------------------

        public static List<string> Styles(string ac) {
            return Disk.Names(Path.Combine(ac, "extension", "weather")).Where(n => !n.StartsWith(".") && !n.StartsWith("kaze") && File.Exists(Path.Combine(ac, "extension", "weather", n, "weather.lua")))
                .OrderBy(n => n, StringComparer.OrdinalIgnoreCase).ToList();
        }

        /// <summary>Any other weather style, in place of Kaze. Null: no CSP weather at all.</summary>
        public static void Other(string ac, string cfg, string style) {
            Restore(cfg);
            var rows = new List<string[]> { new[] { Weather, "BASIC", "ENABLED", style == null ? "0" : "1" } };
            if (style != null) {
                rows.Add(new[] { Weather, "BASIC", "IMPLEMENTATION", style });
                // Pure and Sol only work with their own controller, and look best with their own filter
                var family = style.ToLowerInvariant().StartsWith("pure") ? "pure" : style.ToLowerInvariant().StartsWith("sol") ? "sol" : "base";
                Func<string, bool> mine = n => n != null && n.ToLowerInvariant().Contains(family);
                var controllers = Disk.Names(Path.Combine(ac, "extension", "weather-controllers"));
                var now = Ini.At(cfg, Weather, "BASIC", "CONTROLLER");
                if (!mine(now)) {
                    var c = controllers.FirstOrDefault(n => n.Equals(family, StringComparison.OrdinalIgnoreCase)) ?? controllers.FirstOrDefault(mine);
                    if (c != null) rows.Add(new[] { Weather, "BASIC", "CONTROLLER", c });
                }
                var filter = Ini.At(cfg, "video.ini", "POST_PROCESS", "FILTER");
                if (filter != null && filter.StartsWith("kaze")) {
                    var f = family == "base" ? null : Disk.Names(Path.Combine(ac, "system", "cfg", "ppfilters")).Where(n => n.EndsWith(".ini", StringComparison.OrdinalIgnoreCase)).Select(n => n.Substring(0, n.Length - 4)).FirstOrDefault(mine);
                    rows.Add(new[] { "video.ini", "POST_PROCESS", "FILTER", f ?? "default" });
                }
            }
            Ini.Write(cfg, rows);
        }
    }
}
