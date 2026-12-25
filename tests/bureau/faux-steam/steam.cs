// Un faux Steam : il note ce qu'on lui demande et reste ouvert, comme le vrai.
using System; using System.IO; using System.Threading;
static class Steam {
    static void Main(string[] a) {
        File.AppendAllText(Path.Combine(AppDomain.CurrentDomain.BaseDirectory, "faux-steam.txt"), string.Join(" ", a) + "\r\n");
        if (Array.IndexOf(a, "-applaunch") < 0) Thread.Sleep(20 * 60 * 1000);
    }
}
