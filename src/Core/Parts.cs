using System;
using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Net.Http;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;
using Microsoft.Win32;

namespace Paddock {
    /// <summary>The two Microsoft parts a new Windows comes without: Content Manager can't start without the first, the game without the second.</summary>
    public static class Parts {
        /// <summary>The 32-bit Visual C++, even on a 64-bit PC: Content Manager is a 32-bit program. Without it, all it shows is "Fatal Error … SlimDX".</summary>
        public static bool Cpp {
            get { var d = Environment.GetFolderPath(Environment.SpecialFolder.SystemX86); return File.Exists(Path.Combine(d, "vcruntime140.dll")) && File.Exists(Path.Combine(d, "msvcp140.dll")); }
        }
        /// <summary>The DirectX of 2010, which acs.exe loads. Steam installs it the first time the game is started from Steam.</summary>
        public static bool DirectX(string ac) {
            return new[] { "d3dx11_43.dll", "d3dcompiler_43.dll" }.All(f => File.Exists(Path.Combine(Environment.SystemDirectory, f)) || ac != null && File.Exists(Path.Combine(ac, f)));
        }

        const string CppUrl = "https://aka.ms/vc14/vc_redist.x86.exe";
        static readonly SemaphoreSlim one = new SemaphoreSlim(1);

        /// <summary>Microsoft's own installer: fetched, checked, then run. Nothing to answer but Windows asking for consent.</summary>
        public static async Task GetCpp(string store, Action<string> log) {
            await one.WaitAsync().ConfigureAwait(false);
            try {
                if (Cpp) return;
                var exe = Path.Combine(store, "vc_redist.x86.exe");
                try {
                    try { await Library.Download(CppUrl, exe, CancellationToken.None).ConfigureAwait(false); }
                    catch (Exception e) when (e is HttpRequestException || e is TaskCanceledException || e is IOException) { throw new Failure("Téléchargement de Visual C++ impossible. Vérifie ta connexion."); }
                    using (new FileStream(exe, FileMode.Open, FileAccess.Read, FileShare.Read)) {   // nobody changes it between the check and the start
                        if (!FromMicrosoft(exe)) throw new Failure("Le fichier téléchargé n'est pas signé par Microsoft : je ne l'ouvre pas. Réessaie plus tard.");
                        var code = Run(exe, "/install /passive /norestart");
                        log("Visual C++ : code " + code);
                        var listed = Cpp ? null : Listed();
                        if (listed != null) { code = Run(Path.Combine(Environment.SystemDirectory, "msiexec.exe"), "/fa " + listed + " /passive /norestart"); log("Visual C++, fichiers remis : code " + code); }
                        if (!Cpp) throw new Failure("Visual C++ ne s'est pas installé (code " + code + "). " + (listed == null ? "Redémarre le PC, puis réessaie." : "Désinstalle « Microsoft Visual C++ (x86) » dans les paramètres de Windows, puis réessaie."));
                    }
                } finally { try { Disk.Drop(exe); } catch (Exception e) when (e is IOException || e is UnauthorizedAccessException) { } }
            } finally { one.Release(); }
        }

        /// <summary>Windows has it on its list and won't install it twice, but the files are gone. The package it kept puts them back.</summary>
        static string Listed() {
            using (var root = RegistryKey.OpenBaseKey(RegistryHive.LocalMachine, RegistryView.Registry32))
            using (var all = root.OpenSubKey(@"SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall")) {
                return all?.GetSubKeyNames().Where(n => n.StartsWith("{")).FirstOrDefault(n => {
                    using (var k = all.OpenSubKey(n)) return Regex.IsMatch(k?.GetValue("DisplayName") as string ?? "", @"^Microsoft Visual C\+\+ .*X86 Minimum Runtime - 14\.", RegexOptions.IgnoreCase);
                });
            }
        }

        static int Run(string exe, string what) {
            try {
                using (var p = Process.Start(new ProcessStartInfo(exe, what) { UseShellExecute = true, Verb = "runas" })) { p.WaitForExit(); return p.ExitCode; }
            } catch (Win32Exception e) when (e.NativeErrorCode == 1223) {   // answered No
                throw new Failure("Sans Visual C++, Content Manager ne peut pas démarrer. Réessaie, et réponds Oui quand Windows demande l'autorisation.");
            }
        }

        // Signed by Microsoft, and not one byte changed since -------------------------------------------------

        [StructLayout(LayoutKind.Sequential)]
        struct SignedFile { public int Size; [MarshalAs(UnmanagedType.LPWStr)] public string Path; public IntPtr Handle, Subject; }
        [StructLayout(LayoutKind.Sequential)]
        struct Question { public int Size; public IntPtr Policy, Sip; public int Ui, Revocation, Kind; public IntPtr File; public int State; public IntPtr Data, Url; public int Flags, Context; public IntPtr Settings; }
        [DllImport("wintrust.dll")] static extern int WinVerifyTrust(IntPtr window, ref Guid action, ref Question q);

        public static bool FromMicrosoft(string file) {
            var f = new SignedFile { Size = Marshal.SizeOf(typeof(SignedFile)), Path = file };
            var at = Marshal.AllocHGlobal(f.Size);
            Marshal.StructureToPtr(f, at, false);
            try {
                var q = new Question { Size = Marshal.SizeOf(typeof(Question)), Ui = 2, Kind = 1, File = at };   // no window, a file
                var verify = new Guid("00AAC56B-CD44-11d0-8CC2-00C04FC295EE");
                if (WinVerifyTrust(new IntPtr(-1), ref verify, ref q) != 0) return false;
                using (var c = X509Certificate.CreateFromSignedFile(file)) return Regex.IsMatch(c.Subject, @"(^|, )O=Microsoft Corporation(,|$)");
            } catch (CryptographicException) { return false; }
            finally { Marshal.DestroyStructure(at, typeof(SignedFile)); Marshal.FreeHGlobal(at); }
        }
    }
}
