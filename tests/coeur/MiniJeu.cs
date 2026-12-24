using System;
using System.IO;
using System.Text;

/// <summary>Un petit Assetto Corsa inventé, avec juste ce que Paddock regarde. Rien ici ne vient du vrai jeu.</summary>
static class MiniJeu {
    static string root;
    static void Put(string path, string text, Encoding e = null) {
        var f = Path.Combine(root, path.Replace('/', '\\'));
        Directory.CreateDirectory(Path.GetDirectoryName(f));
        File.WriteAllText(f, text.Replace("\r\n", "\n").Replace("\n", "\r\n"), e ?? new UTF8Encoding(false));
    }

    public const string Surfaces = "[SURFACE_0]\nKEY=ROAD\nFRICTION=0.98\nWAV_PITCH=0\n\n[SURFACE_1]\nKEY=GRASS\nFRICTION=0.6\n";

    public static void Create(string ac, string cfg, string csp, string acs) {
        root = ac;
        Directory.CreateDirectory(ac);
        if (acs != null) File.Copy(acs, Path.Combine(ac, "acs.exe"), true); else Put("acs.exe", "MZ");
        // Une voiture complète, au nom accentué écrit dans l'ancien encodage de Windows
        var c = "content/cars/citroen_ds3/";
        Put(c + "ui/ui_car.json", "{\n\t\"name\": \"Citroën DS3 Racing\",\n\t\"brand\": \"Citroën\",\n\t\"description\": \"ligne 1\nligne 2\"\n}", Encoding.GetEncoding(1252));
        Put(c + "data/car.ini", "[HEADER]\nVERSION=2\n\n[BASIC]\nTOTALMASS=1240 ; avec pilote\n");
        Put(c + "data/engine.ini", "[HEADER]\nPOWER_CURVE=power.lut ; courbe\n[ENGINE_DATA]\nLIMITER=6500\n");
        Put(c + "data/power.lut", "0|10\n1000|90.5\n4000|275\n6500|210 ; fin\n");
        Put(c + "data/tyres.ini", "[HEADER]\nVERSION=10\n[FRONT]\nRADIUS=0.31\nRATE=250000\nDAMP=500\nDY_REF=1.21\nDX_REF=1.2\n[REAR]\nRADIUS=0.31\nRATE=250000\nDAMP=500\nDY_REF=1.2\nDX_REF=1.19\n");
        Put(c + "data/brakes.ini", "[DATA]\nMAX_TORQUE=2100\n");
        Put(c + "data/aero.ini", "[WING_0]\nNAME=BODY\nCHORD=1\nSPAN=1.7\nPOSITION=0,0.2,-0.1\nLUT_AOA_CL=cl.lut\nCL_GAIN=1.0\nANGLE=2\n");
        Put(c + "data/cl.lut", "-10|0.1\n0|0.25\n10|0.9\n");
        Put(c + "data/drivetrain.ini", "[TRACTION]\nTYPE=FWD\n[GEARS]\nCOUNT=6\nGEAR_1=3.5\nGEAR_6=0.79\nFINAL=4.1\n");
        Put(c + "data/setup.ini", "[FINAL_GEAR_RATIO]\nRATIOS=final.rto\n");
        Put(c + "data/final.rto", "3.9|3.9\n4.1|4.1\n");
        Put(c + "data/suspensions.ini", "[BASIC]\nCG_LOCATION=0.62\n[FRONT]\nBASEY=-0.12\nHUB_MASS=38\nSPRING_RATE=32000\n[REAR]\nHUB_MASS=36\nSPRING_RATE=28000\n");
        Put(c + "citroen_ds3.kn5", "kn5");
        Put(c + "sfx/citroen_ds3.bank", "bank");
        Put(c + "sfx/GUIDs.txt", "{a} bank:/citroen_ds3\n{b} event:/cars/citroen_ds3/engine_ext\n{c} event:/cars/citroen_ds3_evo/engine_ext\n");
        Put(c + "skins/00_rouge/preview.txt", "rouge");
        // Une voiture encore emballée, et une à qui il manque des fichiers
        Put("content/cars/emballee/ui/ui_car.json", "{ \"name\": \"Encore emballée\", \"brand\": \"Essai\" }");
        Put("content/cars/emballee/data.acd", "emballé");
        Put("content/cars/abimee/data/car.ini", "[BASIC]\nTOTALMASS=1000\n");
        foreach (var t in new[] { "montarnaud", "magione", "nord/tourist" }) Put("content/tracks/" + t + "/data/surfaces.ini", Surfaces);
        Put("content/tracks/montarnaud/ui/ui_track.json", "{ \"name\": \"Montarnaud\" }");
        Put("content/tracks/montarnaud/montarnaud.kn5", "kn5");
        Put("content/weather/3_clear/weather.ini", "[LAUNCHER]\nNAME=Clear\n");
        Put("system/cfg/ppfilters/default.ini", "[AUTO_EXPOSURE]\nMAX=0.4\n\n[GLARE]\nSHAPE_GHOST_LUMINANCE=1\nSHAPE_STAR_LUMINANCE=1\nSHAPE_BLOOM_LUMINANCE=1\nANAMORPHIC=0\n\n[CHROMATIC_ABERRATION]\nLATERAL_DISPERSION=0,0\n\n[VIGNETTING]\nSTRENGTH=0.2\n\n[COLOR]\nSATURATION=1.1\n");
        Put("system/cfg/ppfilters/autre.ini", "[COLOR]\nSATURATION=1\n");
        if (csp != null) {
            Paddock.Disk.Copy(Path.Combine(csp, "extension"), Path.Combine(ac, "extension"));
            File.Copy(Path.Combine(csp, "dwrite.dll"), Path.Combine(ac, "dwrite.dll"), true);
            Put("extension/weather/pure/weather.lua", "-- une autre ambiance, déjà là\n");
            Put("extension/weather-controllers/pureCtrl static/controller.lua", "-- la sienne\n");
        }
        root = cfg;
        Put("video.ini", "[VIDEO]\nWIDTH=1920\nHEIGHT=1080\nFULLSCREEN=0\nVSYNC=0\nAASAMPLES=4\nANISOTROPIC=8\nSHADOW_MAP_SIZE=2048\n\n[POST_PROCESS]\nENABLED=1\nQUALITY=5\nFILTER=autre\nGLARE=5\n\n[EFFECTS]\nMOTION_BLUR=0\nSMOKE=4\n\n[CUBEMAP]\nSIZE=1024\nFACES_PER_FRAME=3\nFARPLANE=600\n");
        Put("extension/weather_fx.ini", "[BASIC]\nENABLED=1\nIMPLEMENTATION=pure\nCONTROLLER=pureCtrl static\n");
        Put("extension/extra_fx.ini", "[BASIC]\nENABLED=1\n\n[HBAO]\nENABLED=1\nOPACITY=0.6\n\n[SSLR]\nENABLED=1\nSCALE=1\n");
        Race("magione", "", false);
        void Race(string track, string layout, bool online) { Put("race.ini", MiniJeu.Race(track, layout, online, false)); }
    }
    public static string Race(string track, string layout, bool online, bool replay) {
        return "[RACE]\nTRACK=" + track + "\nCONFIG_TRACK=" + layout + "\n\n[REMOTE]\nACTIVE=" + (online ? 1 : 0) + "\n\n[REPLAY]\nACTIVE=" + (replay ? 1 : 0) + "\n\n[CAR_0]\nDRIVER_NAME=Essai\nNATIONALITY=France\nNATION_CODE=FRA\n";
    }
}
