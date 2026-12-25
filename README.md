# Paddock

Une seule app pour Assetto Corsa sur Windows : tuning des voitures, image, crashs, HUD et mods, sans toucher à un fichier de config.

**[Télécharger Paddock.exe](https://github.com/squidyxxx34-prog/paddock/raw/main/Paddock.exe)** (Windows 10 ou 11, 3 Mo, rien à installer)

L'app n'est pas signée. Au premier lancement, Windows affiche un avertissement : clique sur « Informations complémentaires », puis « Exécuter quand même ».

![Les pages de Paddock](docs/apercu.png)

## Ce qu'il y a dedans

| Page | À quoi elle sert |
|---|---|
| **Garage** | Puissance, poids, adhérence, freins, appui et vitesse max, avec des préréglages. L'original ne change jamais : Paddock crée une copie « (Tune) ». |
| **Image** | Kaze, une ambiance pour Custom Shaders Patch : lumière, ombres de contact, exposition et pellicule. Cinq niveaux, et un bouton pour retrouver les réglages d'avant. |
| **Crashs et HUD** | La tôle plie, les pièces se détachent, les barrières se déforment. En solo, les dégâts changent la conduite. |
| **Mods** | 92 mods en un clic et 34 autres sur la page de leur auteur. « Retirer » remet le jeu comme avant. |

## Ce qu'il faut

- Assetto Corsa sur Steam.
- Content Manager. S'il manque, Paddock le télécharge.
- Visual C++ 32 bits, un composant de Microsoft. Sans lui, Content Manager s'arrête sur « Fatal Error … SlimDX ». S'il manque, Paddock l'installe : réponds Oui quand Windows demande l'autorisation.
- DirectX 2010. Steam l'installe la première fois que tu lances le jeu depuis Steam. S'il manque, Paddock te le dit.
- Custom Shaders Patch 0.2.11 ou plus récent. S'il manque, Paddock lance son installation dans Content Manager.

## En ligne

- Les voitures tunées servent à jouer hors ligne : les serveurs les refusent.
- Pour que les dégâts changent la conduite, Paddock ajoute une permission dans le `surfaces.ini` du circuit au départ d'une course solo. Le circuit reprend son fichier d'origine, à l'octet près, au bout de 4 minutes, dès qu'une course en ligne démarre, ou quand Paddock se ferme.

## Compiler

Avec le SDK .NET 8 ou plus récent, sur Windows, macOS ou Linux :

```
dotnet build src/Paddock.csproj -c Release -o out
```

L'app est `out/Paddock.exe`. Kaze, les crashs, le HUD et le catalogue sont emballés dedans. Pour publier une nouvelle version : change `<Version>` dans `src/Paddock.csproj`, compile, et remplace le `Paddock.exe` à la racine.

À chaque envoi, GitHub compile le code et essaie `Paddock.exe` sur un vrai Windows : il installe ce qui manque comme sur un PC neuf, crée une voiture tunée, change les réglages, installe un mod et lance une course avec le vrai Content Manager. Seul le jeu est remplacé par un faux, qui note ce qu'il lit.

## Où est quoi

| Dossier | Contenu |
|---|---|
| `src/Core` | La logique : trouver le jeu, installer ce qui manque à Windows, tuner une voiture, installer Kaze et les mods, donner puis reprendre la permission physique |
| `src/Ui` | Les pages (WPF) |
| `assets/res/kaze` | Kaze, en Lua et HLSL |
| `assets/res/crash` | Les crashs, en Lua, et les pièces mécaniques 3D |
| `assets/res/hud` | Le HUD, en Lua |
| `assets/res/mods` | Le catalogue : l'adresse et l'empreinte de chaque fichier. Aucun mod n'est hébergé ici, ils viennent des dépôts de leurs auteurs. |
| `tests` | Les vérifications du cœur (`coeur`) et l'essai complet sur le bureau de Windows (`bureau`) |

Projet personnel, sans lien avec Kunos Simulazioni, Content Manager ou Custom Shaders Patch.
