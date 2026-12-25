# Fait tourner Paddock sur un vrai Windows, avec les vrais Content Manager et Custom Shaders Patch, et un faux jeu.
# Chaque page est essayée comme à la souris, puis photographiée dans le dossier de sortie.
param(
    [Parameter(Mandatory)][string]$Exe,
    [Parameter(Mandatory)][string]$Coeur,
    [Parameter(Mandatory)][string]$Csp,
    [Parameter(Mandatory)][string]$FauxJeu,
    [Parameter(Mandatory)][string]$FauxSteam,
    [Parameter(Mandatory)][string]$Sortie
)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes, System.Windows.Forms, System.Drawing
Add-Type -Name Ecran -Namespace Essai -MemberDefinition @'
[System.Runtime.InteropServices.StructLayout(System.Runtime.InteropServices.LayoutKind.Sequential, CharSet = System.Runtime.InteropServices.CharSet.Ansi)]
public struct Mode {
    [System.Runtime.InteropServices.MarshalAs(System.Runtime.InteropServices.UnmanagedType.ByValTStr, SizeConst = 32)] public string Nom;
    public short a, b, Taille, c; public int Champs; public int d, e, f, g; public short h, i, j, k, l;
    [System.Runtime.InteropServices.MarshalAs(System.Runtime.InteropServices.UnmanagedType.ByValTStr, SizeConst = 32)] public string m;
    public short n; public int Bits, Largeur, Hauteur, o, p, q, r, s, t, u, v, w, x;
}
[System.Runtime.InteropServices.DllImport("user32.dll", CharSet = System.Runtime.InteropServices.CharSet.Ansi)] public static extern int EnumDisplaySettings(string ecran, int n, ref Mode m);
[System.Runtime.InteropServices.DllImport("user32.dll", CharSet = System.Runtime.InteropServices.CharSet.Ansi)] public static extern int ChangeDisplaySettings(ref Mode m, int options);
public static int Change(int l, int h) { var m = new Mode(); m.Taille = (short)System.Runtime.InteropServices.Marshal.SizeOf(m); EnumDisplaySettings(null, -1, ref m); m.Largeur = l; m.Hauteur = h; m.Champs = 0x180000; return ChangeDisplaySettings(ref m, 0); }
'@

$UI = [System.Windows.Automation.AutomationElement]
$script:rates = 0
$script:lignes = New-Object System.Collections.Generic.List[string]
function Note($t) { Write-Host $t; $script:lignes.Add($t) }
function Verifie($quoi, $ok) { if ($ok) { Note "  ok    $quoi" } else { Note "  RATE  $quoi"; $script:rates++ } }
function Attends($secondes, [scriptblock]$quoi) {
    $fin = (Get-Date).AddSeconds($secondes)
    do { try { if (& $quoi) { return $true } } catch { }; Start-Sleep -Milliseconds 250 } while ((Get-Date) -lt $fin)
    return $false
}

# La fenêtre, et ses boutons retrouvés par leur nom
function Fenetre { $UI::RootElement.FindFirst('Children', (New-Object System.Windows.Automation.PropertyCondition($UI::NameProperty, 'Paddock'))) }
function Trouve($nom, $secondes = 20) {
    $c = New-Object System.Windows.Automation.PropertyCondition($UI::NameProperty, $nom)
    $fin = (Get-Date).AddSeconds($secondes)
    do {
        $f = Fenetre
        if ($f) { $e = $f.FindFirst('Descendants', $c); if ($e) { return $e } }
        Start-Sleep -Milliseconds 250
    } while ((Get-Date) -lt $fin)
    throw "introuvable dans la fenetre : $nom"
}
function Clique($nom, $attente = 700) {
    $e = Trouve $nom
    $null = Attends 10 { $e.Current.IsEnabled }
    $p = $null
    if ($e.TryGetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern, [ref]$p)) { $p.Select() }
    elseif ($e.TryGetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern, [ref]$p)) { $p.Invoke() }
    elseif ($e.TryGetCurrentPattern([System.Windows.Automation.TogglePattern]::Pattern, [ref]$p)) { $p.Toggle() }
    else { throw "ne se clique pas : $nom" }
    Start-Sleep -Milliseconds $attente
}
function Photo($nom, [switch]$Tout) {
    $r = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
    if (-not $Tout) { $b = (Fenetre).Current.BoundingRectangle; $r = [System.Drawing.Rectangle]::Intersect($r, (New-Object System.Drawing.Rectangle([int]$b.X, [int]$b.Y, [int]$b.Width, [int]$b.Height))) }
    $i = New-Object System.Drawing.Bitmap($r.Width, $r.Height)
    $g = [System.Drawing.Graphics]::FromImage($i)
    $g.CopyFromScreen($r.Location, [System.Drawing.Point]::Empty, $r.Size)
    $i.Save((Join-Path $Sortie "$nom.png"), [System.Drawing.Imaging.ImageFormat]::Png)
    $g.Dispose(); $i.Dispose()
}
function Reglage($fichier, $cle) { $m = Select-String -LiteralPath $fichier -Pattern "^\s*$cle\s*=\s*([^;]*)" | Select-Object -First 1; if ($m) { $m.Matches[0].Groups[1].Value.Trim() } }

# Le PC : Steam, le jeu, ses réglages -----------------------------------------------------------------------
New-Item -ItemType Directory -Force $Sortie | Out-Null
$os = Get-CimInstance Win32_OperatingSystem
Note "$($os.Caption) $($os.Version), .NET Framework $((Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\NET Framework Setup\NDP\v4\Full').Release)"
$null = [Essai.Ecran]::Change(1920, 1080)
Note "ecran : $([System.Windows.Forms.Screen]::PrimaryScreen.Bounds.Size)"
$steam = "${env:ProgramFiles(x86)}\Steam"; $jeu = "$steam\steamapps\common\assettocorsa"
$cfg = Join-Path ([Environment]::GetFolderPath('MyDocuments')) 'Assetto Corsa\cfg'
$etat = "$env:LOCALAPPDATA\Paddock"; $journal = "$etat\paddock.log"
& $Coeur poser $jeu $cfg $Csp $FauxJeu
if ($LASTEXITCODE) { throw 'le mini jeu ne se pose pas' }
Copy-Item $FauxSteam "$steam\steam.exe"
[IO.File]::WriteAllText("$steam\steamapps\libraryfolders.vdf", "`"libraryfolders`"`n{`n`t`"0`"`n`t{`n`t`t`"path`"`t`t`"$($steam.Replace('\','\\'))`"`n`t}`n}`n")
New-Item -Force HKCU:\Software\Valve\Steam | Out-Null
Set-ItemProperty HKCU:\Software\Valve\Steam SteamPath $steam.ToLower().Replace('\', '/')

# Un PC neuf : Visual C++ 32 bits n'y est pas encore, et Content Manager s'arrête sur une erreur
$cpp = "$env:windir\SysWOW64\vcruntime140.dll", "$env:windir\SysWOW64\msvcp140.dll"
$directx = "$env:windir\System32\d3dx11_43.dll", "$env:windir\System32\d3dcompiler_43.dll"
function La($fichiers) { @($fichiers | Where-Object { Test-Path $_ }).Count -eq @($fichiers).Count }
Note "au depart : Visual C++ 32 bits $(La $cpp), DirectX 2010 $(La $directx), DirectX 2010 en 32 bits $(Test-Path "$env:windir\SysWOW64\d3dx11_43.dll")"
$essai = Join-Path $Sortie '..\content-manager'
New-Item -ItemType Directory -Force $essai | Out-Null
curl.exe -sSfL --retry 3 -o "$essai\cm.zip" https://acstuff.club/app/latest.zip
Expand-Archive -Force "$essai\cm.zip" $essai
function SansCpp { foreach ($f in $cpp) { if (Test-Path $f) { Rename-Item $f "$(Split-Path $f -Leaf).$([Guid]::NewGuid().ToString('N')).hors" } } }
foreach ($q in @(Get-ItemProperty 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*' | Where-Object { $_.DisplayName -match '^Microsoft Visual C\+\+ .*X86 (Minimum|Additional) Runtime - 14\.' })) {
    $u = Start-Process msiexec "/x $($q.PSChildName) IGNOREDEPENDENCIES=ALL /quiet /norestart" -PassThru -Wait
    Note "        desinstalle $($q.DisplayName) : code $($u.ExitCode)"
}
if (La $cpp) { Note '        les fichiers sont restes, je les mets de cote'; SansCpp }
$chemin = $env:PATH; $env:PATH = "$env:windir\System32;$env:windir"   # des outils de cette machine ont la version 64 bits dans leur dossier
$c = Start-Process "$essai\Content Manager.exe" -PassThru
$env:PATH = $chemin
Verifie 'sans Visual C++, Content Manager s''arrete sur l''erreur' (Attends 60 { $c.Refresh(); $c.MainWindowTitle -eq 'Fatal Error' })
Start-Sleep 1
Photo '0-erreur' -Tout
$c | Stop-Process -Force
Remove-Item -Recurse -Force "$env:LOCALAPPDATA\AcTools Content Manager", HKCU:\Software\Classes\acmanager -ErrorAction SilentlyContinue

# Content Manager sait déjà où est le jeu, comme sur un PC où il a servi
$cm = "$env:LOCALAPPDATA\AcTools Content Manager"
New-Item -ItemType Directory -Force $cm | Out-Null
[IO.File]::WriteAllText("$cm\Values.data", "version: 2`n_ac_root`t$($jeu.Replace('\','\\'))`n_wizardVersion`t2")
$circuit = "$jeu\content\tracks\montarnaud\data\surfaces.ini"
$avant = [Convert]::ToBase64String([IO.File]::ReadAllBytes($circuit))

try {
    Note "`nPremier lancement"
    $p = Start-Process $Exe -PassThru
    $t = [Diagnostics.Stopwatch]::StartNew()
    $vu = Attends 60 { Trouve 'Il manque Visual C++' 1 }
    Verifie "s'ouvre, trouve le jeu et voit ce qui manque ($([int]$t.Elapsed.TotalSeconds) s)" $vu
    Verifie 'installe les crashs et le HUD' (Attends 15 { (Test-Path "$jeu\apps\lua\KazeCrash\KazeKit.kn5") -and (Test-Path "$jeu\apps\lua\KazeHUD\KazeHUD.lua") })
    Start-Sleep 1
    Photo '1-pc-neuf'
    Clique 'Installer'
    Verifie 'installe Visual C++' (Attends 240 { La $cpp })
    if (-not (La $directx)) {
        Verifie 'voit que DirectX manque' (Attends 60 { Trouve 'Il manque DirectX' 1 })
        Start-Sleep 1
        Photo '1-directx'
        Clique 'Lancer depuis Steam' 2000
        Verifie 'demande a Steam de lancer le jeu' ([IO.File]::ReadAllText("$steam\faux-steam.txt").Contains('-applaunch 244210'))
        # Ce que le vrai Steam fait au premier lancement du jeu
        curl.exe -sSfL --retry 3 -o "$essai\directx.exe" https://download.microsoft.com/download/8/4/A/84A35BF1-DAFE-4AE8-82AF-AD2AE20B6B14/directx_Jun2010_redist.exe
        Start-Process "$essai\directx.exe" "/Q /T:$((Resolve-Path $essai).Path)\directx" -Wait
        $d = Start-Process "$essai\directx\DXSETUP.exe" '/silent' -PassThru -Wait
        Note "        DirectX : code $($d.ExitCode), fichiers la : $(La $directx)"
    }
    Verifie 'est pret, sans avoir ete relance' (Attends 60 { Trouve 'Prêt à rouler' 1 })
    Start-Sleep 1
    Photo '1-accueil'

    Note "`nGarage"
    Clique 'Garage' 1500
    Clique 'Citroën DS3 Racing'
    Clique 'Rue+'
    Clique 'Créer la version tunée'
    Verifie 'cree la version tunee' (Attends 30 { Test-Path "$jeu\content\cars\citroen_ds3_pdk\paddock-tune.json" })
    Verifie 'propose de la supprimer' ([bool](Trouve 'Supprimer la copie'))
    Start-Sleep 1
    Photo '2-garage'

    Note "`nImage"
    Clique 'Image'
    Clique 'Kaze Max'
    Verifie 'active Kaze Max' (Attends 30 { (Reglage "$cfg\extension\weather_fx.ini" 'IMPLEMENTATION') -eq 'kaze' -and (Test-Path "$jeu\extension\weather\kaze\kaze.lua") })
    Start-Sleep 1
    Photo '3-image'
    Clique "Couper Kaze et retrouver mes réglages d'avant"
    Verifie "retrouve l'ambiance d'avant" (Attends 15 { (Reglage "$cfg\extension\weather_fx.ini" 'IMPLEMENTATION') -eq 'pure' -and (Reglage "$cfg\video.ini" 'FILTER') -eq 'autre' })
    Clique 'Kaze Ultra'
    Verifie 'active Kaze Ultra' (Attends 15 { (Reglage "$cfg\video.ini" 'FILTER') -eq 'kaze' })

    Note "`nCrashs et HUD"
    $reglages = "$jeu\apps\lua\KazeCrash\settings.ini"
    Clique 'Crashs et HUD'
    Clique 'Fort'
    Verifie 'passe les crashs en fort' (Attends 10 { (Reglage $reglages 'FORCE') -eq '1.2' })
    Clique 'Réaliste'
    Verifie 'revient en realiste' (Attends 10 { (Reglage $reglages 'FORCE') -eq '0.8' })
    Photo '4-crashs'

    Note "`nMods"
    Clique 'Mods' 1200
    Clique 'Manette'
    Clique 'Installer'
    Verifie 'telecharge et installe un mod' (Attends 90 { @(Get-ChildItem "$etat\mods" -Filter *.json -ErrorAction SilentlyContinue).Count -eq 1 })
    Start-Sleep 1
    Photo '5-mods'
    Clique 'Retirer'
    Verifie 'le retire' (Attends 15 { @(Get-ChildItem "$etat\mods" -Filter *.json).Count -eq 0 })

    Note "`nContent Manager"
    Clique 'Accueil'
    SansCpp   # abîmé : Windows croit que Visual C++ est là, ses fichiers n'y sont plus
    Clique 'Télécharger et ouvrir Content Manager'
    $ouvert = Attends 240 { Get-Process 'Content Manager' -ErrorAction SilentlyContinue | Where-Object MainWindowHandle -ne 0 }
    Verifie 'repare Visual C++ au passage' (La $cpp)
    Verifie 'le telecharge et l''ouvre' $ouvert
    Start-Sleep 15
    Verifie 'sans erreur' (-not (Get-Process 'Content Manager' | Where-Object MainWindowTitle -eq 'Fatal Error'))
    Photo '6-content-manager' -Tout

    Note "`nCourse, lancee par le vrai Content Manager"
    Clique 'Y rouler'
    $trace = "$jeu\faux-jeu.txt"
    Verifie 'demarre' (Attends 90 { Test-Path $trace })
    Start-Sleep 2
    Photo '7-course' -Tout
    $lu = if (Test-Path $trace) { [IO.File]::ReadAllText($trace) } else { '' }
    $lu.Trim().Split("`n") | ForEach-Object { Note "        $($_.Trim())" }
    Verifie 'la permission physique est la au depart' $lu.Contains('permission physique : OUI')
    Verifie 'le filtre est celui de Kaze' ($lu -match 'filtre : kaze\s')

    Note "`nFermeture"
    $fenetre = (Fenetre).GetCurrentPattern([System.Windows.Automation.WindowPattern]::Pattern)
    $fenetre.Close()
    Start-Sleep 3
    Verifie 'reste pres de l''horloge tant que Content Manager est ouvert' (-not $p.HasExited -and -not (Fenetre))
    Start-Process $Exe -Wait
    Verifie 'revient quand on le relance' (Attends 10 { Fenetre })
    Get-Process 'Content Manager', 'acs' -ErrorAction SilentlyContinue | Stop-Process -Force
    Start-Sleep 2
    (Fenetre).GetCurrentPattern([System.Windows.Automation.WindowPattern]::Pattern).Close()
    Verifie 'se ferme pour de bon' (Attends 15 { $p.HasExited })
    Verifie 'le circuit est rendu a l''octet pres' ([Convert]::ToBase64String([IO.File]::ReadAllBytes($circuit)) -eq $avant)

    Note "`nMenu Demarrer et diagnostic"
    $p = Start-Process $Exe -PassThru
    Clique 'Ajouter Paddock au menu Démarrer et au bureau' 2500
    Verifie 'raccourcis' ((Test-Path "$env:APPDATA\Microsoft\Windows\Start Menu\Programs\Paddock.lnk") -and (Test-Path (Join-Path ([Environment]::GetFolderPath('Desktop')) 'Paddock.lnk')))
    Clique 'Fichier de diagnostic' 4000
    $diag = "$env:USERPROFILE\Downloads\Paddock-diagnostic.txt"
    Verifie 'fichier de diagnostic, sans le nom du compte' ((Test-Path $diag) -and -not ([IO.File]::ReadAllText($diag) -match [regex]::Escape($env:USERNAME)))
    if (Test-Path $diag) { Copy-Item $diag $Sortie }
    (Fenetre).GetCurrentPattern([System.Windows.Automation.WindowPattern]::Pattern).Close()
    Verifie 'se referme' (Attends 15 { $p.HasExited })
} catch {
    Verifie "arret imprevu : $_ ($($_.InvocationInfo.ScriptLineNumber))" $false
    try { Photo '0-au-moment-de-l-arret' -Tout } catch { }
}
if (Test-Path $journal) {
    $texte = [IO.File]::ReadAllText($journal)
    Verifie 'aucune erreur dans le journal' (-not ($texte -match 'ERREUR|coincé'))
    Copy-Item $journal $Sortie
}
Get-ChildItem "$cm\Logs" -Filter 'Main Log*' -ErrorAction SilentlyContinue | Sort-Object LastWriteTime | Select-Object -Last 1 | Copy-Item -Destination (Join-Path $Sortie 'content-manager.log')
Get-Process Paddock, 'Content Manager', acs, steam -ErrorAction SilentlyContinue | Stop-Process -Force
Note "`n$(@($script:lignes | Where-Object { $_ -match '^  ok' }).Count) verifications passees, $($script:rates) ratees"
[IO.File]::WriteAllLines((Join-Path $Sortie 'resume.txt'), $script:lignes)
exit [int]($script:rates -gt 0)
