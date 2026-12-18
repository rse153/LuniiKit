# Lunii pour macOS

App native macOS (SwiftUI) et outil en ligne de commande pour gérer les histoires d'une
**Lunii** (v1, v2, v3) ou d'une **Flam** : installer des packs, les ranger, les cacher,
régler le mode nuit, sauvegarder… Réécriture propre de [Lunii.QT](https://github.com/o-daneel/Lunii.QT).

> Projet indépendant, ni affilié ni soutenu par Lunii SAS. « Lunii », « Flam » et « Luniistore » sont des
> marques de leurs propriétaires. Les histoires officielles restent protégées : ce projet ne permet pas
> de les copier ni de les partager.

## Installer / lancer

```sh
./scripts/build-app.sh          # → build/Lunii.app et build/lunii (universels arm64 + Intel)
open build/Lunii.app
```

Pour le développement : `xcrun swift run LuniiApp` (ou `--open <dossier>` pour utiliser une copie de carte SD),
`xcrun swift test` pour les tests (`swift run` / `swift test` suffisent si `swift` est bien celui de Xcode).

### Signer et publier (Xcode)

Le projet Xcode (`Xcode/project.yml`, généré avec [XcodeGen](https://github.com/yonaskolb/XcodeGen) :
`cd Xcode && xcodegen generate`) contient l'app Mac et l'app iPhone. Pour signer avec ton compte,
crée `Xcode/Local.xcconfig` (ignoré par git) :

```
DEVELOPMENT_TEAM = ABCDE12345
LUNII_BUNDLE_ID = com.example.lunii
```

`tools/release_mac.sh` (DMG notarisé) et `tools/deploy_iphone.sh` lisent leurs réglages personnels
(`NOTARY_KEY_ID`, `NOTARY_ISSUER`, `NOTARY_KEY`, `DEVICE`) dans l'environnement ou dans `tools/release.env`, lui aussi ignoré.

## Formats de packs acceptés

| Format | Reconnu par | Lunii v1/v2 | Lunii v3 | Flam |
|---|---|---|---|---|
| STUdio (`story.json` + `assets/`) | `story.json` | ✅ | ✅ | ✅ (fw 2.x) |
| Lunii non chiffré (`.plain.pk`) | `uuid.bin` | ✅ | ✅ | ✅ (fw 2.x) |
| Lunii v2 chiffré (dossier `<uuid>/ni li ri si…`) | `ri` déchiffrable | ✅ | ✅ | ✅ (fw 2.x) |
| Sauvegarde Lunii v3 | `bt` de 32 octets | — | même appareil | — |
| Flam natif (`.lua` / `.lsf`) | extension | — | — | ✅ |

Conteneurs : **zip, 7z** (LZMA, LZMA2, PPMd, BCJ2), **.pk, rar, tar.gz/xz** ou simple dossier, ouverts via le `tar`
(libarchive) intégré à macOS : aucune dépendance. Les images sont converties en BMP 4 bits 320×240, les sons
non conformes (pas MP3 44,1 kHz mono) passent par **ffmpeg**, inclus dans l'app, les tags ID3 sont retirés.

Ajouter un format = écrire un lecteur dans `Sources/LuniiKit/Pack/PackReader.swift` qui produit un `StoryPack`
(liste de fichiers normalisés + transformation) : l'écriture sur l'appareil est commune à tous les formats.

## Fonctions

- Détection automatique au branchement, plusieurs appareils, espace libre
- **Diagnostic de branchement** : l'app surveille aussi le port USB. Une Lunii vue sur le bus dont la carte ne se monte pas
  (câble de charge seule, application qui réinitialise l'USB au branchement, carte illisible), ou un refus de macOS
  d'accéder aux volumes amovibles, est expliqué à l'écran au lieu d'un simple « Branche ta Lunii ». Idem dans `lunii devices`
- Installation par glisser-déposer (fichiers ou dossiers entiers), file d'attente, annulation
- **Installation sûre** : écrite dans un dossier temporaire, vérifiée (index, ressources, clés, `bt`)
  puis mise en place ; une installation interrompue ne laisse jamais d'histoire cassée
- Ordre (glisser, ⌘↑ ⌥↑ ⌥↓ ⌘↓), cacher (protège de la synchro Luniistore), mode nuit par histoire,
  réglages du mode nuit (`.cfg`), suppression
- Titres, descriptions et images du catalogue officiel ; titres des packs perso mémorisés ; import de la base STUdio
- **Simulateur** : essaie une histoire (sur l'appareil ou un pack pas encore installé) avec écran, molette, OK, maison
- Vérification d'intégrité et réparation des autorisations (v1/v2), histoires perdues (récupérer / effacer)
- Export `.plain.pk` des histoires perso, sauvegarde liée à l'appareil sinon ;
  **les histoires officielles ne sont jamais exportées sous une forme partageable**
- Lunii v3 : clés dérivées du `.md` (firmware 3.x), copie de secours du `.md`, import d'un fichier de clés
- macOS : désactive Spotlight sur la carte, supprime `._*` et `.DS_Store`, éjection propre
- Reprend les fichiers de Lunii.QT s'ils existent (`~/.lunii-qt` : clés, catalogues, miniatures)

## Ligne de commande

```
lunii devices | info | list [--sizes] | inspect <pack>
lunii install <packs ou dossiers…>
lunii remove|hide|show <uuid…>      lunii nightmode on|off <uuid…>
lunii move up|down|top|bottom <uuid…>
lunii config --night-mode on --stories 3 --limit-volume on
lunii export --all --to ~/Sauvegardes      lunii verify [--repair]
lunii lost [--recover|--delete]            lunii catalog refresh|search|import-studio
lunii keys <fichier>    lunii clean    lunii eject
```
`-d <chemin>` choisit l'appareil s'il y en a plusieurs. `LUNII_HOME` change le dossier de données
(par défaut `~/Library/Application Support/Lunii`).

## Architecture

```
Sources/LuniiKit   cœur, sans interface
  Crypto/          XXTEA (tours Lunii), AES-CBC, chiffrement des 512 premiers octets
  Device/          .md/.mdf, Storyteller (install, index, cacher, nuit, export, intégrité…), .cfg
  Pack/            lecture des formats → StoryPack, compilation STUdio, graphe + simulateur
  Media/           BMP RLE4, LIFF (Flam), MP3/ffmpeg
  Archive/ Catalog/ System/
Sources/lunii      CLI (swift-argument-parser)
Sources/LuniiApp   app SwiftUI
Tests/             tests sur cartes SD simulées (v2, v3 md6/md7, Flam) et vecteurs de chiffrement de référence
```

## Créer ses propres histoires

« Mes créations » (barre latérale) assemble des fichiers audio en une histoire Lunii : un écran titre, puis un épisode par fichier, choisi à la molette. Chaque écran prend ton image (recadrée en 320×240) ou une carte avec le titre écrit. Chaque titre est annoncé par la voix de synthèse de macOS, par un fichier ou par un enregistrement au micro (utile pour les langues sans voix de synthèse, comme le basque). Le résultat est un pack STUdio : il va dans la bibliothèque, s'installe sur toutes les Lunii et la Flam, ou s'exporte en .zip. Les projets restent modifiables dans `~/Library/Application Support/Lunii/creations/`.

## Portabilité iOS

`LuniiKit` compile aussi pour iOS 17+ ; l'app iPhone est dans `Phone/`. Tout le cœur est partagé : chiffrement,
`.md`/`.cfg`, Storyteller, lecture des packs, STUdio, BMP/LIFF, inspection MP3 et retrait des tags, catalogue,
sauvegardes. Deux briques passent par des backends interchangeables, `Archive.backend` (`ArchiveBackend`) et
`AudioConverter.transcoder` (`AudioTranscoder`) : sur macOS ce sont `bsdtar` et ffmpeg, sur iOS ils lèvent
pour l'instant « … pas encore disponible sur iPhone ». Les contrôles de sécurité (liens symboliques, chemins
`..` via `Archive.destination(of:in:)`) restent dans le code commun. Backends iOS à écrire : zip via une
bibliothèque comme ZIPFoundation, 7z via le LZMA SDK (domaine public), audio par décodage AVFoundation +
encodeur LAME lié à l'app ; pas de RAR. Accès à l'appareil : l'iPhone (USB-C) voit la carte comme un disque
FAT32 externe que l'utilisateur choisit dans `UIDocumentPicker` (dossier à accès « security-scoped ») ;
la détection et l'éjection (`Volumes`) restent propres à macOS. Lunii v1 non prise en charge.

## Conformité avec Lunii.QT

`scripts/conformance/run.sh` installe les mêmes packs (STUdio zip/7z, `.plain.pk`, v2 chiffré) avec Lunii.QT
et avec ce projet sur des cartes simulées (Lunii v2, v3 `.md` v6 et v7, Flam) puis compare les cartes
**octet par octet** : les 16 combinaisons sont identiques. Seule différence voulue : en 7z, Lunii.QT oublie de
retirer les tags ID3 des sons ; ici ils sont retirés comme pour les zip.

## Au-delà de Lunii.QT

- **Sauvegardes de carte** : copie complète sur le Mac (automatique au branchement, une fois par jour), incrémentale (fichiers identiques partagés). Restauration sur le même appareil, ou **transfert** des histoires vers une nouvelle Lunii/Flam (les officielles se retéléchargent via Luniistore). `lunii backup create|list|restore|transfer`
- **Collections** : « Le soir », « Vacances »… un clic n'affiche que ces histoires (les autres sont cachées, pas effacées). `lunii collection save|apply|list|delete`
- **Bibliothèque** (`~/Documents/Lunii` par défaut, ou celle de STUdio) : packs rangés sur le Mac, état installé/non installé, réinstallation en un clic ; les packs installés y sont copiés automatiquement. `lunii library scan|add`
- **Stockage** : graphique d'occupation, plus grosses histoires, doublons, histoires ni sauvegardées ni dans la bibliothèque. `lunii report`
- **Volume harmonisé** à l'installation (ffmpeg loudnorm, −16 LUFS). `lunii install --normalize`
- **ffmpeg inclus** : version réduite (~4 Mo, universelle) compilée par `scripts/build-ffmpeg.sh` depuis les sources officielles (empreintes figées, signature PGP vérifiée) : décodage audio, encodeur MP3 LAME, rééchantillonnage, loudnorm. Build LGPL, licences dans `Lunii.app/Contents/Resources/ffmpeg-licenses`. Le CLI utilise celui de l'app ou, à défaut, celui du système (`LUNII_FFMPEG` pour forcer un chemin).
- **Firmware** : téléchargement du dernier firmware avec le compte Luniistore (mot de passe jamais stocké). `lunii firmware --email …`
- Compatibilité STUdio : nœud `squareOne` en tête, son silencieux pour les nœuds sans audio, option aléatoire (`optionIndex = -1`) dans le simulateur.

## Pas encore fait

- Tests sur du vrai matériel

## Contribuer

Issues et pull requests bienvenues. Les tests (`swift test`) tournent sans matériel : les cartes SD et les
packs de `Tests/LuniiKitTests/Fixtures` sont synthétiques (générés par `scripts/conformance/gen_fixtures.py`).
Ne joins jamais de pack officiel, de fichier `.md`/`.mdf` ni de clés d'un vrai appareil à une issue.

## Licence

[GPL-3.0](LICENSE) : le format et le comportement viennent de Lunii.QT (GPL-3.0).
Composants tiers : LAME (`Sources/CLame`, LGPL-2.0+), ffmpeg compilé par `scripts/build-ffmpeg.sh` (LGPL),
swift-argument-parser (Apache-2.0), ZIPFoundation (MIT), SWCompression (MIT).
