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
- `NativeDownloads/` — **Pixie 1.5** vendorizzato da vitrine (commit `25deb9a6`, GPL-3.0, vedi `SOURCE.md`),
  costruito "per forma del codice" (senza profilo di indirizzi) da `NativeDownloads/tools/build_eevee.py`.
  Le uniche modifiche al codice di vitrine sono elencate in cima a `NativeDownloads/SOURCE.md`.
- `layout/Library/Application Support/EeveeSpotify.bundle/<lingua>.lproj/Localizable.strings` — traduzioni;
  le chiavi mancanti ricadono sull'inglese.
- `Tests/<Nome>/main.swift` — test senza dipendenze, compilati con `swiftc` nel workflow `builddeb.yml`.

## Build

| Workflow | File | Cosa fa |
|---|---|---|
| Build rootless + RootHide .debs + Draft Release | `.github/workflows/builddeb.yml` | Compila il tweak dal codice, esegue i test, crea una **release bozza** con i due `.deb` (rootless arm64, RootHide arm64e). |
| Create IPA Packages | `.github/workflows/build-and-release-yourself.yml` | Prende un'IPA decriptata e un `.deb` (entrambi per URL), inietta il tweak, toglie la Watch app, **aggiunge Pixie 1.5** (`build_eevee.py`, report nel log dello step), crea anche la variante `-patched` (zxPluginsInject per il sideload). |

`buildpatched.yml`/`buildnopatch.yml` e gli script locali (`Scripts/build-injected-ipa.sh`, `build-ipa-local.sh`)
usano lo stesso `build_eevee.py`. Il vecchio `native-downloads.yml` (controlli Pixie 1.4) è stato tolto; i due test
Pixie rimasti (`NativeLyricsOfflineCache`, `PixieStartupLogging`) girano in `builddeb.yml`.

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
- Pixie: **1.5** per forma del codice (tappa 1 del piano, non ancora provata sul telefono).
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

## Piano (handoff): portare Pixie 1.5 su 9.2.10 dentro Eevee

**Stato tappa 1 (2026-12-21): codice fatto, da collaudare.** Pixie 1.4 sostituito da 1.5, build per forma nei
workflow IPA, colla minima: `SAPRewriteOfflineConfig` riesportato (copia customize di Eevee),
`pixieCompanionPresent` ora guarda `SAPCreateDownloadsSettings` (presente in 1.5), il riepilogo d'avvio di Eevee
(`EeveePixieStartupSummary`) scrive `Pixie 1.5: admitted` oppure `[ERROR] Pixie 1.5: not admitted ...` da
`SAPRuntimeProfileAdmitted`. Funzionano già via `dlsym`: riga "Download manager" nelle impostazioni
(`SAPCreateDownloadsSettings`), log (`EeveePixieLog`). Spenti finché non si fa la tappa 2/3 (i simboli 1.4 non
esistono in 1.5 e Eevee degrada senza errori): bottone download artista, lettura brani scaricati per i testi
offline, riga Offline Backup (Eevee non mette ancora l'attributo `offline-backup`), traduzioni di Pixie (1.5 chiede
`SGL` con il testo inglese, Eevee non lo esporta → testi Pixie in inglese). Sorgente vitrine clonato fuori dal repo
nella scratchpad della sessione (va ri-clonato in una sessione nuova).

**Obiettivo.** Download nativi di Spotify su **9.2.10** restando su EeveeSpotify. Pixie 1.4 qui va solo su
9.2.0/9.2.2. Pixie **1.5** (in [vitrine](https://github.com/My-Name-Is-Jeff/vitrine) v1.0.0-beta.24, GPL-3.0,
`vendor/vitrine-pixie/NativeDownloads/`) su 9.2.10 si costruisce "per forma del codice" senza profilo di
indirizzi (`tools/build_vitrine_9190.py --generic`). Quindi **non serve reverse engineering da zero**: il
lavoro è leggere il sorgente di vitrine (Python/ObjC leggibile) e adattarlo a Eevee. Le strade scartate:
costruire con **xtool** (compila solo SwiftPM/Xcode, non Theos né patch Mach-O → la build resta su GitHub
Actions) e fare un tool **da zero** (rifarebbe tutto il RE già risolto da Pixie).

**Vincoli di questa sessione.** Niente compilazione o test in locale (no Mac/Xcode/iPhone qui). Ogni giro:
modifica → build su GitHub Actions (~20-40 min) → il proprietario firma e installa (SideStore/Feather/xtool)
→ prova sul telefono → riporta. Il traguardo (Pixie 1.5 generico su 9.2.10 dentro **Eevee**) non è mai stato
avviato da nessuno, nemmeno da vitrine su 9.2.10: unico collaudatore è il proprietario, su più giri, senza
garanzia di riuscita. Sorgente vitrine clonato in `/home/user/my-name-is-jeff/vitrine` (sola lettura, NON in
questo repo).

**Cosa la build `--generic` applica su 9.2.10** (per forma, senza indirizzi): restriction guard
(`patch_restriction_guard.py`), argomento della richiesta chiave (`patch_key_request_shape.py`), default di
Offline access/Backup (`patch_offline_access_default.py`, `patch_offline_backup_default.py`) e testi offline
(`patch_lyrics_offline_cache.py`). **Restano spenti** su generic: export audio, native trace, diagnostica da
profilo. A runtime `SAPRuntimeProfileAdmitted` accende Pixie solo se l'UUID dell'eseguibile e i byte della
patch combaciano; la build scrive `GenericBuild.h` con l'UUID 9.2.10 `822de92a98b6334d9b6b32553faa105b`.

**La differenza grossa — la "colla".** I due Pixie espongono API diverse:
- Eevee (1.4) chiama: `SAPRewriteOfflineConfig`, `SAPCreateDownloadsSettings`,
  `SAPUpdateArtistDownloadsExternal`, `SAPFetchDownloadedTrackURIs`, `SAPNativeDownloadCompletionSetActive`,
  `SAPStartupReport`, `SAPArtistURIForHeader`, `SAPFetchOfflineLyricsMetadata`, `SAPLocalized`. Ponte in
  `Sources/EeveeSpotifyC/PixieArtistDownloads.m` (+ simboli `EeveePixie*`) e lato Swift
  `Lyrics/OfflineLyricsDownloader.swift`, `NativeLyricsMetadata.swift`.
- vitrine (1.5) chiama: `SAPRewriteOfflineAccountAttributes` (+ gestione del 304), `SAPOfflineBackupPatched`,
  `SAPReadTrackOfflineState`, `SAPDownloadTrackReporting`, `SAPShowArtistDownloads`, `SAPShowBanner`,
  `SAPOfflineLyrics{Patched,Requested,Removed}`. Testi via `SAPT()`→`SGL`, UI/banner e riscrittura attributi
  via `tweak/Sources/Shared/Pixie/` e `AdNetwork.x`.
  Il porto deve riagganciare la colla di Eevee ai simboli 1.5, mantenendo la localizzazione di Eevee
  (`EeveeLocalizedString`) e il suo stack testi offline (`EeveeOfflineLyricsDownloader`), mappando i nomi delle
  notifiche. **Punto più rischioso:** la riscrittura degli *account attributes* va agganciata ai network hook
  di Eevee (`HttpClientURLSessionHooks.x.swift` / `DataLoaderServiceHooks.x.swift`) togliendo
  `If-None-Match`/`If-Modified-Since` e rigiocando l'ultima risposta sul 304 — se sbagliata Spotify **cancella
  i download**.

**Tappe (ognuna finisce con una prova sul telefono):**
1. *Vendoring + build.* Sostituire `NativeDownloads/` 1.4 con l'albero 1.5 di vitrine (111 file diversi + nuovi:
   `AlbumMetadata.m`, `AVAudioHooks.m`, `EncodedAudio.m`, `SourceGraph.c`, `SupportLog*`, ...), portare
   `build_vitrine_9190.py --generic` dentro `Scripts/build-injected-ipa.sh` (passo `add_pixie`, al posto di
   `build_eevee_9192.py`) e nei workflow IPA. Obiettivo: IPA che **compila** con Pixie su 9.2.10 e all'avvio
   `SAPRuntimeProfileAdmitted` = true (colla ancora minima/stub). Verifica: build verde, report
   `offline_backup.applied`, l'app si avvia.
2. *Colla minima.* Un brano: voce "Download" nel menu ⋯ del player via `SAPDownloadTrackReporting` +
   `SAPReadTrackOfflineState`, e la riscrittura attributi nei network hook di Eevee. Prova: scarichi una
   canzone, si ascolta offline.
3. *Il resto.* Download di artisti/album/playlist, pagina "Gestisci download", riga Offline Backup in Libreria,
   testi offline, dispositivi. Export/diagnostica restano spenti su generic.

**Licenza.** Pixie è GPL-3.0 (Glongq); Eevee è GPL. Compatibili, ma nel vendoring vanno mantenuti
`LICENSE`, `SOURCE.md` e i file di provenienza di `vitrine-pixie`, con credito a Glongq/vitrine.

**Alternativa più veloce, se il porto si arena:** usare **vitrine così com'è** (fork del proprietario →
workflow "Build IPA" con "Build in Pixie") per avere i download su 9.2.10 subito, rinunciando all'interfaccia
e alle funzioni di Eevee.
