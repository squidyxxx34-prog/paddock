// Un faux jeu : Content Manager le lance à la place du vrai, et il note ce que le vrai lirait au départ d'une course.
using System;
using System.IO;
using System.Threading;

static class Acs {
    static string Key(string file, string section, string key) {
        var now = "";
        foreach (var line in File.ReadAllLines(file)) {
            var t = line.Trim();
            if (t.StartsWith("[")) now = t;
            else if (now == "[" + section + "]" && t.StartsWith(key + "=")) return t.Substring(key.Length + 1);
        }
        return "";
    }
    static void Main() {
        string ac = AppDomain.CurrentDomain.BaseDirectory, cfg = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.MyDocuments), "Assetto Corsa", "cfg"), race = Path.Combine(cfg, "race.ini");
        string track = Key(race, "RACE", "TRACK"), surfaces = Path.Combine(ac, "content", "tracks", track, Key(race, "RACE", "CONFIG_TRACK"), "data", "surfaces.ini");
        Action<string> say = t => File.AppendAllText(Path.Combine(ac, "faux-jeu.txt"), DateTime.Now.ToString("HH:mm:ss.fff ") + t + "\r\n");
        say("départ : " + Key(race, "RACE", "MODEL") + " à " + track + ", " + (int)(DateTime.Now - File.GetLastWriteTime(race)).TotalMilliseconds + " ms après l'écriture de race.ini");
        say("permission physique : " + (File.Exists(surfaces) && File.ReadAllText(surfaces).Contains("ALLOW_APPS=1") ? "OUI" : "NON"));
        say("filtre : " + Key(Path.Combine(cfg, "video.ini"), "POST_PROCESS", "FILTER"));
        Thread.Sleep(12000);
        say("fin");
    }
}
