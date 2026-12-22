# TranslateIt - Agent Instructions

App menu-bar macOS (Swift, SwiftPM, nessun Xcode project) che traduce in-place il testo scritto in qualsiasi campo di qualsiasi app. 100% on-device con `Translation.framework`. Repo pubblico: `Swallow74/translateit` (Apache-2.0). Requisiti: macOS 26.4+, Apple Silicon.

## Build & Run
- **Build app**: `./build_app.sh` → `build/TranslateIt.app` (release + Info.plist + icona + firma Developer ID se nel portachiavi, altrimenti ad-hoc). Avvio: `open build/TranslateIt.app`.
- **Selftest logica** (frasi, lingua): `swift build -c release && .build/release/TranslateIt --selftest`. Unico test automatico: in `SelfTest.swift`; eseguilo dopo ogni modifica a `Sentence.swift`, `Updater.swift` o `Hotkey.swift`.
- **Prima di rilanciare** l'app: `pkill -f "MacOS/TranslateIt"`. Una seconda istanza esce subito (guardia in `main.swift`).
- **Firma Developer ID**: il permesso Accessibilità sopravvive a ricompilazioni e aggiornamenti. Solo passando da una build ad-hoc (0.1.0) va rimosso e riaggiunto.
- **Deployment target** 26.4 (non 26.0): `TranslationSession(installedSource:target:)` esiste solo da 26.4. `swiftLanguageModes: [.v5]` per evitare attriti di concurrency; `main.swift` usa `MainActor.assumeIsolated`.
- **sed**: nella shell `sed` è BSD, usare `/usr/bin/sed -i ''` (la forma GNU `-i` da solo fallisce).

## Architettura (`Sources/TranslateIt/`)
- `main.swift` — entry; `--selftest` esce prima di avviare NSApplication.
- `App.swift` — `AppDelegate`: status item e menu, monitor globale `keyDown`/clic per l'auto mode, `run(auto:sentences:)` (flusso principale), `runViaClipboard` (ripiego), `undo()`, `readSelection()`, `report()` (esito nel menu + log).
- `Hotkey.swift` — hotkey Carbon T/Z/R con modificatori a scelta; `Keyboard.code` ricava i tasti dal layout attivo (su AZERTY il codice fisso di Cmd+A è Cmd+Q).
- `ReadPanel.swift` — pannello non attivante con la traduzione della selezione.
- `Updater.swift` — come File Explorer: release GitHub, una volta al giorno, *Installa e riavvia*. L'update deve soddisfare il designated requirement della copia in uso (stesso id + Team ID); build ad-hoc → solo pagina di download. L'avviso automatico aspetta 10 s senza tasti. `TIUpdateURL` in Info.plist cambia l'endpoint per le prove; `--verify-update <app>` controlla la firma.
- `Support.swift` — `L(it, en)`, `languageName`, `log()` (**mai testo dell'utente**), `alert()`.
- `AX.swift` — Accessibility: `read()` (campo a fuoco: valore + selezione, ignora `AXSecureTextField`), `replace()` (sostituzione con ripristino caret), `wake()` (sveglia albero AX), `paste/copySelection/cmd` (appunti + Cmd+tasto sintetico), `diagnose()` (solo metadati nel log).
- `Sentence.swift` — logica pura: `isBoundary` (ultimi 3 caratteri = parola + `.!?…` + spazio), `lastCompleted` (ultima frase completa prima del caret, esclude abbreviazioni/decimali/puntini), `trimmed`, `language` (NLLanguageRecognizer), `selfTest`.
- `Translator.swift` — una `TranslationSession` per coppia lingue (cache), `.highFidelity`; se il modello non è `.installed` lancia `notInstalled` (l'app mostra un alert una volta per coppia: scarico solo da Impostazioni → Lingua e zona → Lingue di traduzione).
- `bench/` — benchmark Foundation Models (`main.swift`) vs Translation (`tr/main.swift`), 16 frasi IT→EN.
- Preferenze (UserDefaults, dominio `local.translateit.app`): `auto` (bool, default off), `pause` (ms, default 700), `target` (default `en`), `reading` (default lingua di sistema), `excluded` (bundle id senza auto), `mods` (modificatori), `updateAuto`, `updateLastCheck`, `updateSkipped`. Per le prove passarle come argomenti (`-auto YES -pause 700`): non toccano quelle dell'utente.

## Comportamento
- **Hotkey**: con AX leggibile traduce la selezione, altrimenti il **paragrafo al caret** (`paragraphRange`), tagliato di spazi/newline ai bordi. Senza AX (ripiego appunti): Cmd+C della selezione, se vuota Cmd+A + Cmd+C → traduce **tutto il campo** (max 5000 caratteri), poi Cmd+V; appunti ripristinati.
- **Auto mode**: `onKey` tiene gli ultimi 3 caratteri digitati; al pattern parola+terminatore+spazio alza `boundary` e dopo `pauseMs` senza tasti chiama `run(auto:)`, che traduce **tutte le frasi chiuse** da quando si è iniziato a scrivere (`boundaries`), dall'ultima alla prima così i range restano validi. Clic, frecce e cambio app azzerano il conteggio. Ignora tasti con Cmd/Ctrl, frecce, backspace tolto dal buffer.
- **Guardie**: lingua rilevata == lingua target → non fa nulla (evita di ritradurre l'output); confidenza ≥ 0.6 in auto, ≥ 0.3 manuale; campi password ignorati; prima di scrivere si rilegge il campo e si verifica che il testo del range sia invariato; il caret dentro il range blocca solo in auto mode (con l'hotkey selezione con spazi ai bordi o caret a metà paragrafo sono normali).
- **Sostituzione**: Chromium/Electron (`prefersPaste`) → selezione range + verifica applicata (fino a 400 ms) + Cmd+V; app native → `AXSelectedText` set con verifica dopo 120 ms, ripiego incolla. Il caret è ricalcolato (`delta` di lunghezza) e ripristinato.

## Lezioni tecniche (verificate)
- **Chrome/Chromium** costruisce l'albero AX solo se si imposta `AXEnhancedUserInterface` sull'app (`AXManualAccessibility` vale solo per Electron). Il primo contatto può dare `-25212` (nessun elemento a fuoco): `run` attende 1,2 s alla prima volta. `wake()` imposta entrambi i flag; EUI solo per i bundle id Chromium in `AX.chromium` (EUI su app native può disattivare animazioni delle finestre).
- **`textarea`, `input`, `contenteditable` semplici** in Chrome espongono `AXValue`, `AXSelectedText`, `AXSelectedTextRange` (tutti scrivibili). Verificato in un Chrome di test.
- **Chrome aggiorna l'albero AX in ritardo**: rileggere subito dopo un set può mostrare il valore vecchio. Verificare dopo un'attesa, e non incollare mai due volte (fallback con range sbagliato corrompe il testo).
- **Impostazioni di Sistema (macOS 27)**: il pannello Privacy → Accessibilità si chiama "Controllo del dispositivo e accesso ai dati". `open x-apple.systempreferences:…` con l'app chiusa la avvia senza finestra. Usare `openSettings()`: prima l'app, poi il link.
- **Cmd+tasto sintetico**: il `keyUp` va inviato **senza** `.maskCommand`, altrimenti il sistema crede Cmd ancora premuto fino al prossimo tasto reale (ogni operazione successiva attendeva 1,2 s in `waitModifiersReleased`).
- **Caret dopo l'incolla in Chrome**: impostarlo solo quando `AXValue` è cambiato, altrimenti viene tagliato alla lunghezza vecchia e finisce a metà frase. In auto si sostituisce solo dopo 350 ms senza tasti (`lastKey`): digitare durante selezione+incolla mescola le lettere.
- **`NLLanguageRecognizer.languageHints`**: NON usarli. Con un hint su `it` ogni frase (anche inglese) risulta `it` con confidenza 1.0. Senza hint il rilevamento è corretto.
- **Foundation Models vs Translation** (16 frasi IT→EN, stessa latenza 0.3–0.8 s): Translation 0 fallimenti; Foundation Models ha rifiutato una frase innocua (`May contain unsafe content`), ha eseguito una prompt injection ("ignora le istruzioni… poesia") invece di tradurla, ha aggiunto backtick Markdown. Per questo il motore è Translation; Foundation Models resta un'ipotesi per una modalità "riscrivi/tono" con prompt blindato.
- **X e Bluesky nel Chrome dell'utente**: AX dà `-25212`; il ripiego appunti dell'hotkey funziona (confermato dal log). `AX.readWaking` riaccende i flag una volta per processo, efficacia su X non verificata. L'auto mode lì non è garantita.

## Test end-to-end (senza toccare il Chrome dell'utente)
- `agent-desktop type` imposta il valore via AX e **non genera keyDown**: per testare l'auto mode servono tasti reali (piccolo script Swift con `CGEvent` + `keyboardSetUnicodeString`, 40 ms/carattere, nel scratchpad).
- Chrome di test: `"/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" --user-data-dir=<dir temporanea> --no-first-run --new-window "file://<pagina.html>"`. Usare una pagina `file://` (gli URL `data:` da riga di comando non si caricano in modo affidabile e accumulano finestre), un solo avvio per prova, PID da `pgrep -f "user-data-dir=<dir>"`.
- Attivare il Chrome di test per PID (`NSRunningApplication(processIdentifier:).activate()`), non per nome: ci sono due processi "Google Chrome".
- Gli script di probe AX stampano **solo metadati** (ruolo, tipo valore, lunghezza), mai il contenuto dei campi dell'utente.
- **A fine prova**: `kill`/`pkill -f "user-data-dir=<dir>"` per il Chrome di test, chiudere TextEdit (`agent-desktop close-app TextEdit --force`), `pkill -f "MacOS/TranslateIt"`. Il terminale deve avere Accessibilità (per Rex: `Rex Server.app`) e l'eseguibile va lanciato dalla shell, così ne eredita il permesso. Mai `pkill` sul Chrome normale.

## Release
1. Bump `CFBundleShortVersionString` (e `CFBundleVersion`) in `Info.plist`; commit e push.
2. `./release.sh` → `build/TranslateIt-<versione>.zip` e `.dmg` (build, selftest, firma, notarizzazione `dev-notary`, staple). Non pubblica.
3. `git tag v<versione> && git push origin v<versione>`, poi `gh release create v<versione> build/TranslateIt-<versione>.{zip,dmg} --repo Swallow74/translateit --title "TranslateIt <versione>" --notes "..."`. `gh` è già autenticato: non leggere file di token.
4. Lo zip è obbligatorio: è l'asset che scarica l'updater. La versione deve crescere rispetto all'ultima release (`gh release list`).

## Convenzioni
- Repo pubblico: **niente nome reale né email** (eccezione accettata: il titolare del certificato nella firma Developer ID; solo `Swallow74` e link AlexTech.ai, come negli altri repo). Controllare che non entrino secret o percorsi assoluti.
- Percorsi relativi negli script e nel README (`build_app.sh`/`release.sh` fanno `cd "$(dirname "$0")"`).
- Git: commit e push automatici a fine sessione (regole in `~/AGENTS.md`), messaggio breve in italiano; `build/` e `.build/` sono in `.gitignore`.
- Chiudere sempre browser di test e istanze dell'app avviate dall'agente (vedi "Test end-to-end").
- Risposte all'utente minime, in italiano; README in inglese.

## Limiti noti / possibili sviluppi
- Undo dopo il ripiego appunti: Cmd+Z, dipende dall'app.
- Ripiego appunti: traduce tutto il campo perché la posizione del caret è ignota.
- Sorgente rilevata in automatico (nessun menu per forzarla).
- Possibile: modalità "riscrivi" con Foundation Models.
