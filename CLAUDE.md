# CLAUDE.md

Note di lavoro per questo fork di EeveeSpotifyReincarnated (`notgabry/EeveeSpotifyReincarnated`).
Tenerle aggiornate a ogni modifica, build o decisione.

## Regole di lavoro

- Lavorare **solo su `Master`**: niente branch nuovi, niente pull request, push diretto su `Master`.
- Commit e qualsiasi cosa pubblicata su GitHub vanno fatti **a nome del proprietario**:
  - `git config user.name "Gabriele Leone"`
  - `git config user.email "74418125+notgabry@users.noreply.github.com"`
  - nessuna riga `Co-Authored-By`, `Claude-Session` o firma "Generated with Claude Code" in commit, PR, release o commenti.
- **A ogni nuova build su GitHub Actions eliminare le run precedenti** (e quindi i loro artifact): deve restare solo l'ultima.
- Parlare con il proprietario in italiano.

## Progetto

Tweak Theos (Swift + Objective-C, libreria Orion) per Spotify iOS. Le build si fanno solo con GitHub Actions
(runner macOS): in questo ambiente non ci sono né Swift né Xcode, quindi il codice non si compila in locale.

- `Sources/EeveeSpotify/` — tweak in Swift (`Tweak.x.swift` è l'avvio, impostazioni in `Settings/`).
- `Sources/EeveeSpotifyC/` — parte in Objective-C/C, ponti verso Pixie (`PixieArtistDownloads.m`).
- `Sources/EeveeSpotify/LiquidGlass/` — interfaccia "glass" per iOS 26 (tab bar, mini player, player).
- `NativeDownloads/` — **Pixie 1.4**, il modulo dei download nativi di Spotify. Funziona solo su
  Spotify **9.2.0 e 9.2.2** (patch a indirizzi fissi dell'eseguibile).
- `layout/Library/Application Support/EeveeSpotify.bundle/<lingua>.lproj/Localizable.strings` — traduzioni;
  le chiavi mancanti ricadono sull'inglese.
- `Tests/<Nome>/main.swift` — test senza dipendenze, compilati con `swiftc` nel workflow `builddeb.yml`.

## Build

| Workflow | File | Cosa fa |
|---|---|---|
| Build rootless + RootHide .debs + Draft Release | `.github/workflows/builddeb.yml` | Compila il tweak dal codice, esegue i test, crea una **release bozza** con i due `.deb` (rootless arm64, RootHide arm64e). |
| Create IPA Packages | `.github/workflows/build-and-release-yourself.yml` | Prende un'IPA decriptata e un `.deb` (entrambi per URL), inietta il tweak, toglie la Watch app, crea anche la variante `-patched` (zxPluginsInject per il sideload). **Non aggiunge Pixie.** |
| Pixie 1.4 — Spotify 9.2.0 and 9.2.2 | `.github/workflows/native-downloads.yml` | Controlli su Pixie, parte da sola a ogni push su `Sources/` o `NativeDownloads/`. |

Flusso completo per un'IPA aggiornata:
1. Avviare `builddeb.yml` su `Master` (input `tag`, `release_name`, `prerelease`).
2. La release è una **bozza**: il file non si scarica da fuori finché il proprietario non la pubblica
   (questa sessione non ha il permesso di creare/modificare/pubblicare release su GitHub → 403).
3. Avviare `build-and-release-yourself.yml` con `ipa_url`, `tweak_url` = link del `.deb` rootless della
   release pubblicata, `upload_method=artifacts`.
4. L'IPA si scarica dagli artifact della run (serve il login su GitHub).

Altri limiti di questa sessione su GitHub: non può eliminare branch remoti (403) né creare/modificare release.

## Stato attuale

- Spotify usato per le IPA: **9.2.10** (IPA decriptata fornita dal proprietario).
- Tweak: EeveeSpotify **7.5.1**.
- Release `v7.5.1-unstream` (prerelease, pubblicata): contiene ancora la vecchia funzione unstream, che è
  stata **tolta** dal codice. Va sostituita con una nuova release quando si rifà il `.deb`.
- Branch remoto `claude/magical-planck-opu9l8`: già unito in `Master`, da eliminare a mano da GitHub.

## Cronologia

- **Download offline con unstream** — aggiunti e poi **rimossi completamente** su richiesta del proprietario.
- **Fix tab bar glass con banner "Slow connection"/offline** (`LiquidGlass/GlassTabBar.x.swift`,
  `GlassNowPlayingBar.x.swift`): la barra lascia almeno 49pt sopra la safe area inferiore e il mini player
  si sposta di conseguenza. Non ancora verificato sul telefono.
- **Fix workflow IPA**: la Watch app restava nell'IPA perché `zip` aggiornava l'archivio esistente senza
  togliere i file cancellati (errore di installazione `InvalidCompanionAppBundleIdentifier` con
  SideStore/LiveContainer). Ora l'IPA viene ricreata da zero e un passo di verifica fa fallire la build se la
  Watch app è ancora presente. Sistemati anche l'upload dell'IPA `-patched` (variabile sbagliata) e
  l'ordine delle icone alternative. Build verificata: entrambe le IPA senza Watch app.

## Da decidere / in corso

- **Download nativi su Spotify 9.2.10.** Pixie 1.4 qui supporta solo 9.2.0/9.2.2. Il progetto
  [vitrine](https://github.com/My-Name-Is-Jeff/vitrine) (v1.0.0-beta.24, GPL-3.0) contiene **Pixie 1.5**
  (`vendor/vitrine-pixie/NativeDownloads/`), che su 9.2.10 si compila "per forma del codice" senza profilo
  (`tools/build_vitrine_9190.py --generic`); secondo la sua documentazione quella build su 9.2.10 non è
  ancora stata avviata su un telefono. Il Pixie di vitrine differisce da quello di EeveeSpotify in 111 file
  ed è legato alle funzioni di vitrine (`SGL`, `SGPixieLyricsBridge`, `AdNetwork.x`, `PixieDownloads.m`).
