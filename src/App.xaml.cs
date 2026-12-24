using System;
using System.IO;
using System.IO.Pipes;
using System.Linq;
using System.Text;
using System.Threading;
using System.Windows;
using System.Windows.Threading;

namespace Paddock {
    public partial class App : Application {
        const string Name = "Paddock-une-seule-fois";
        Mutex only;
        MainWindow window;

        protected override void OnStartup(StartupEventArgs e) {
            base.OnStartup(e);
            bool first;
            only = new Mutex(true, Name, out first);
            if (!first) { Tell(e.Args); Shutdown(); return; }
            DispatcherUnhandledException += (s, x) => {
                Engine.I?.Log("ERREUR " + x.Exception);
                Engine.I?.Say(x.Exception is Failure ? x.Exception.Message : "Quelque chose a coincé : " + x.Exception.Message, true);
                x.Handled = true;
            };
            AppDomain.CurrentDomain.UnhandledException += (s, x) => Engine.I?.Log("ERREUR FATALE " + x.ExceptionObject);
            SessionEnding += (s, x) => { Engine.I?.Dispose(); window?.Leave(); };
            Engine.I = new Engine(Dispatcher);
            window = new MainWindow();
            window.Show();
            Hear();
            window.Begin(e.Args);
        }

        /// <summary>A second Paddock only hands its files over to the first one.</summary>
        static void Tell(string[] args) {
            try {
                using (var p = new NamedPipeClientStream(".", Name, PipeDirection.Out)) {
                    p.Connect(2000);
                    var d = Encoding.UTF8.GetBytes(string.Join("\n", args));
                    p.Write(d, 0, d.Length);
                }
            } catch (Exception e) when (e is IOException || e is TimeoutException || e is UnauthorizedAccessException) {
                MessageBox.Show("Paddock est déjà ouvert, mais il ne répond pas. Ferme-le dans le Gestionnaire des tâches, puis relance-le.", "Paddock");
            }
        }
        void Hear() {
            new Thread(() => {
                while (true) {
                    try {
                        using (var p = new NamedPipeServerStream(Name, PipeDirection.In, 1)) {
                            p.WaitForConnection();
                            var text = new StreamReader(p, Encoding.UTF8).ReadToEnd();
                            Dispatcher.BeginInvoke(new Action(() => { window.Back(); window.Take(text.Split('\n').Where(x => x != "").ToArray()); }));
                        }
                    } catch (Exception e) when (e is IOException || e is UnauthorizedAccessException) { Thread.Sleep(1000); }
                }
            }) { IsBackground = true }.Start();
        }

        protected override void OnExit(ExitEventArgs e) { Engine.I?.Dispose(); base.OnExit(e); }
    }
}
