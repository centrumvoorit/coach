# Plan — Nederlands in MeetingCoach

Status: fase 0 + 1 gebouwd op deze branch (2026-08-08) — validatie op macOS
staat nog uit (`xcodegen` + push gate + NL-spike met echte audio). Fase 2–6
nog niet begonnen. Dit document is het bouwplan voor Nederlandse
taalondersteuning; `PLAN.md` (het bevroren originele bouwplan) blijft
onaangeroerd. Verkenning gedaan op commit 7bf59ce (2026-08-08); alle
regelnummers verwijzen naar die stand.

## Context

MeetingCoach is vandaag een volledig Engelstalig product, op drie lagen tegelijk:

1. **ASR**: Parakeet **v2** (Engels-only) is de primaire engine; de SFSpeech-fallback staat hard op `en-US` (`Engine/AudioCaptureManager.swift:278,740`). Een Nederlands gesprek levert dus al bij de bron een kapot transcript op.
2. **Signalen/heuristieken**: alle woordenlijsten zijn Engels — vraagdetectie (wh-words/aux-inversie in `Engine/TranscriptAnalysis.swift`), hedges, agreement-backchannels, next-step-frasen, weekdagen/maanden, ~200 titel-stopwoorden (`Models/TranscriptSearch.swift`) — plus alle 20 nudge-teksten hardcoded Engels in `Engine/Signals/*.swift`.
3. **LLM**: vier system-prompts (review, live coach, naam-inferentie, note-distiller) zijn Engels zonder taal-instructie; `Models/MeetingReview.parse` matcht uitsluitend Engelse sectiekoppen — een Nederlands antwoord valt als één ongeparsede blob in `summary`.

Er is geen lokalisatie-infrastructuur (geen .xcstrings, ~460 Engelse UI-literals) en geen taal-instelling.

**Doel**: end-to-end werken voor Nederlandse meetings — NL-transcriptie, NL-bewuste signalen, NL-nudges, NL-review/titels — via een schone taal-abstractie die met precies twee talen (en, nl) shipt. NL-interface (UI-chrome) is een aparte, laatste fase.

**Geverifieerde sleutelfeiten** (web-research, 2026-08-08):
- FluidAudio **0.15.5 (de huidige pin) bevat Parakeet v3 al** (`AsrModelVersion.v3`, multilingual, 25 talen incl. NL) — geen dependency-bump nodig. v2/v3-caches co-existeren automatisch (aparte HF-repo-dirs onder Application Support/FluidAudio).
- v3 scoort **7,5% WER op FLEURS-Nederlands** (Whisper-large-v3-klasse), maar FLEURS is voorgelezen spraak — echte meetings worden slechter; vroeg valideren.
- FluidAudio's eigen advies: v2 blijft beter voor Engels long-form (en v3 geeft op sommige bestanden lege transcripties). Dus: **en → v2 (ongewijzigd), nl → v3**; Engelse gebruikers merken niets.
- SFSpeech nl-NL on-device is niet statisch gedocumenteerd → runtime-check via de bestaande `supportsOnDeviceRecognition`-guard; Parakeet is toch de voorkeurs-engine.

## Fase 0 — Taal-instelling + plumbing (geen gedragswijziging)

- **Nieuw** `Models/MeetingLanguage.swift`: `enum MeetingLanguage: String { case en, nl }` met `systemDefault` (nl als systeemtaal nl is, anders en).
- Setting `meetingLanguage` in `ViewModels/SettingsViewModel.swift` (zelfde UserDefaults-didSet-patroon als `semanticCoachEnabled`); Picker in `Views/GeneralSettingsView.swift` ("Meeting language: English / Nederlands") met caption: geldt voor transcriptie/coaching/notes, niet voor de UI.
- Distributie via static holder (huisstijl: `ParakeetDownloadState.shared` e.d.): `LanguageLexicon.current` + `MeetingLanguage.active`, gezet bij app-start en bij sessiestart in `LiveSessionViewModel` (vóór `SignalEngine`-constructie, :197/:392). Sessies snapshotten de taal; wissel geldt vanaf de volgende sessie.
- Per-sessie-override: nu niet; noteer als toekomstwerk (pre-call-sheet of auto-detect via v3 language-ID).
- Valideren: volledige push gate groen, alles op `en` = no-op. **Los shipbaar.**

## Fase 1 — ASR (los shipbaar: NL-transcriptie + EN-coaching is al nuttig)

Bestanden: `Engine/ParakeetTranscriber.swift`, `Engine/ParakeetDownloadState.swift`, `Engine/AudioCaptureManager.swift`.

1. `ParakeetEngine`: mapping taal→versie (en→`.v2`, nl→`.v3`); `isCachedOnDisk(for:)` en `ensureLoaded(language:)` met `loadedVersion`-tracking (herladen bij taalwissel kost enkele seconden bij sessiestart).
2. `ParakeetDownloadState`: `.v2` (:58) parameteriseren op actieve taal; wissel naar nl triggert direct de v3-download vanuit de setting-didSet. Download-UI toont modelnaam ("Parakeet v3 — meertalig"). v2-cache laten staan (worst case 2×~600 MB; cleanup is toekomstwerk).
3. SFSpeech-fallback (:278, :740): locale uit `MeetingLanguage.active` (en→en-US, nl→nl-NL); bestaande `supportsOnDeviceRecognition`-guard blijft de runtime-check. Foutmelding :1094 taalbewust maken.
4. `TranscriptCleanup.swift:166` diacritic-folding blijft (alleen match-normalisatie); NL-lijsten pre-folded schrijven (één→een).

Valideren: **eerst een spike** — echte NL-opname door de tests/asr-rig met v3 vóór fase 2–4; handmatige NL-sessie; bestaande EN-asr-cases ongewijzigd groen.

## Fase 2 — `LanguageLexicon`-abstractie (twee substappen)

### 2a. Extractie (alleen en — byte-identieke refactor)

**Nieuw**: `Engine/LanguageLexicon.swift` (struct + `static var current`, default `.en`), `Engine/LexiconEN.swift`, `Engine/LexiconNL.swift`.

Struct centraliseert álle lijsten + nudge-strings, gegroepeerd per consumer:

- TextAnalysis: `whWords, auxWords, subjectWords, stopWords`
- Signalen: `agreementPhrases/Words` (YesMan), `hedgeMarkers, anchorWords` (VagueAnswer), `nextStepPhrases`, `tripwires, engagementPhrases` (HighStakes), `timeCheckStopWords`, `positive` (4 lijsten + openMarkers), `parkedPhrases`
- Cleanup/search/review: `wakeWords, greetings, titleStopWords, nameBlocklist, nameParticles` (tussenvoegsels!), `weekdays, months`, `commitmentPatterns`, `adviceLines`, `vocabularyGlosses`
- Nudge-strings: velden + format-functies voor geïnterpoleerde ("\(minsLeft)min left — …")
- LLM-knoppen: `nudgeWordBudget` (en 8, nl 10), `languageDirective`, `reviewFewShot`, `ownerUnclear/noDeadline`-literals

Consumers wisselen van private lijsten naar `LanguageLexicon.current.<veld>` — call sites verder onaangeroerd. Geraakte bestanden: `TranscriptAnalysis.swift`, de 8 Engels-dragende + alle 20 nudge-dragende `Signals/*.swift`, `DeterministicReview.swift`, `TranscriptSearch.swift`, `TrainingExample.swift` (NL-aliassen **additief** — lookup-unie van beide talen), `TranscriptCleanup.swift`, `NoteDistiller.swift`. De 3 nieuwe lexicon-bestanden toevoegen aan de `swiftc`-lijst van `bench/backtest.sh` (en sigcheck indien nodig).

**Kritieke validatie**: push gate groen met **nul diff** in de bestaande golden files — dit is de wacht tegen het grootste churn-risico.

### 2b. NL-inhoud (`LexiconNL.swift`)

Seed-lijsten (implementeerder breidt uit; lowercase, pre-folded):

- **whWords**: wat, hoe, waarom, wanneer, waar, wie, welke, welk, hoeveel, hoezo, waarvoor, waarmee, waardoor, waarover
- **auxWords** (inversievragen "Kun je…", "Heb je…", "Is er…"): kun, kunnen, kan, zal, zullen, zou, zouden, wil, willen, moet, moeten, mag, mogen, ga, gaat, gaan, heb, hebben, heeft, ben, bent, is, zijn, was, waren, wordt, worden, doe, doet, doen, vind, vinden, denk, denken, weet, weten, klopt
- **subjectWords**: je, jij, u, we, wij, jullie, ik, hij, zij, ze, het, dit, dat, men, iemand, iedereen, er, die, deze
- **stopWords** (~70): de, het, een, en, of, maar, want, dus, als, dan, … + spreektaal (nou, hè, hoor, eh, uhm, gewoon, eigenlijk, even, echt)
- **agreement** (YesMan/backchannels): ja, jazeker, klopt, precies, prima, zeker, inderdaad, absoluut, akkoord, is goed, eens, helder, duidelijk, snap ik, tuurlijk, oké, top, komt goed, doen we, klinkt goed, uhu, mm, hmm
- **hedges**: misschien, wellicht, waarschijnlijk, binnenkort, op termijn, zo snel mogelijk, we zien wel, in principe, min of meer, ongeveer, een paar weken, als het goed is, hopelijk, ik ga mijn best doen
- **anchors**: weekdagen maandag…zondag, maanden januari…december, vandaag, morgen, volgende week, eind van de week/maand, uiterlijk, deadline + cijfers
- **nextStepPhrases**: actiepunt(en), ik stuur, ik mail, ik plan, ik pak dit op, ik regel, ik zorg dat, laten we inplannen, wie pakt dit op, deadline, uiterlijk, vervolgstappen, vervolgafspraak, ik kom erop terug, terugkoppeling + weekdagen
- **tripwires**: opzeggen, stoppen, ontslag, budget, te duur, concurrent, escalatie, risico, vertraging, klacht, ontevreden, contract, juridisch, boete; **engagement**: begrijp ik goed, vertel eens, hoe bedoel je, wat speelt er
- **nameParticles** (tussenvoegsels): van, de, der, den, ter, ten, te, van der, van den, van de, in 't, 't
- **20 NL-nudges**, bijv. talkTime "Je bent lang aan het woord — geef terug", yesMan "Ze zeggen alleen ja — vraag door", stackedQuestions "Eén vraag tegelijk", vagueAnswer "Vaag antwoord — pin een datum vast", timeCheck "\(minsLeft) min over — leg vervolgstappen vast"

NB: NL-vraagdetectie leunt zwaarder op aux-inversie (geen do-support); de bestaande `aux + subject`-regel in `isQuestionSentence` werkt direct met de NL-sets, plus `?` uit Parakeet v3-interpunctie.

## Fase 3 — LLM-laag

### 3a. Protocolbesluit: **Engelse sectielabels blijven** (machineprotocol)

`MeetingReview.parse` blijft onaangeroerd. NL-prompt zegt: *labels exact zoals gegeven (TITLE:, SUMMARY:, …), alle inhoud in het Nederlands*. Kleine modellen houden getrainde Engelse scaffolding beter vast; labels worden nooit raw in de UI getoond. Wel checken dat `"(owner unclear)"`/`"(no deadline set)"` nergens special-cased zijn — die worden lexicon-velden (`(eigenaar onduidelijk)`, `(geen deadline afgesproken)`).

### 3b. `Engine/PromptBuilder.swift`

- Taal-directive + few-shot uit lexicon. Voor nl toevoegen: "Write ALL content in Dutch (Nederlands). The five section labels stay exactly in English as given."
- **NL few-shot** (Engelse labels, NL-inhoud) — drop-in voor het blok :38–50, bijv. `TITLE: Sanne · marges productlancering / SUMMARY: De lanceringen liggen op schema, maar de marge is het echte nieuws … / NEXT STEPS: - Sanne — margemodel plus one-pager — uiterlijk vrijdag [critical]`.
- En passant de stale regel ":107 Write the four sections…" corrigeren (er zijn er vijf).

### 3c. `Engine/SemanticCoach.swift`

- Builtin-signaaldefinities blijven Engels (modelinstructies); voor nl toevoegen: "The transcript is in Dutch. Write every nudge in Dutch."
- Woordbudget uit lexicon (en 8, nl 10) in prompttekst én defensieve clip (:298).
- Custom rubric-beschrijvingen (gebruikerstekst) passeren onaangeroerd.

### 3d. `Engine/SpeakerNameInference.swift` — tussenvoegsel-fix

`looksLikeName` (:137): 1–4 tokens; eerste/laatste token gekapitaliseerd, binnentokens mogen lowercase `nameParticles` zijn ("Jan van der Berg", "Anne de Vries"). EN-gedrag ongewijzigd (lege particle-set).

### 3e. Overig

`DeterministicReview` (NL commitment-regexes: `ik (stuur|regel|plan|pak|zorg|lever)`, `(voor|uiterlijk) (maandag|…)`, 12 NL-advieszinnen), `TranscriptSearch` (NL-stopwoorden/blocklist/greetings), `NoteDistiller` (NL-glosses + "reply in Dutch").

### 3f. Model

Geen codewijziging; in de catalogus-copy noteren dat voor NL het 9B-model (qwen3.5:9b / glm4:9b) de aanrader is; 4B werkt maar is zwakker in NL.

Valideren: reviews van 2–3 echte NL-transcripten op qwen3.5:4b én 9b; `MeetingReview.parse` levert alle vijf secties (geen blob-fallback) in ≥9/10 runs; semantische nudges NL en binnen budget.

## Fase 4 — NL-default-rubric

**Aparte `Resources/default_rubric_nl.yaml`** (volledige NL-beschrijvingen + nudges) — rubric is gebruikers-editbare *data*, dus een NL-bestand houdt het bewerkverhaal coherent en `Models/Rubric.swift` onaangeroerd.

- First-launch-copy naar `active.yaml` kiest het bestand van de effectieve taal.
- Taalwissel later: pristine `active.yaml` (gelijk aan een van beide defaults) → omwisselen; door gebruiker bewerkt → laten staan + hint in Settings.
- `Rubric.builtInDefault` blijft de Engelse Swift-mirror (laatste redmiddel). `tests/rubric/yamlcheck` uitbreiden: NL-bestand structureel valideren (zelfde ids/signalen als EN; alleen proza verschilt).

## Fase 5 — Tests & push gate

1. **ASR**: `cases/case_nl.json` + fixtures via `say -v Xander` (nl-NL) in `gen_audio.sh`, met runtime-voicecheck (`say -v '?' | grep -qi xander || SKIP`) — nooit hard falen. Rig krijgt een versie-vlag zodat de nl-case `.v3` laadt. `score.py`: nl-fixture zonder cijfers schrijven en nummer-normalisatie voor nl overslaan (simpelst). Gate-beleid: nl-case start **warn-only** (WER ≤ 0.20 synthetisch), blocking na baseline. EN-cases ongewijzigd blocking.
2. **Nudges**: `fixtures/shape_parakeet_nl.txt` — NL-script dat yesMan (reeks "ja/klopt/prima"), vagueAnswer, nextSteps, stackedQuestions laat vuren — + golden `expected_parakeet_nl.txt`. Harness zet `LanguageLexicon.current = .nl` vóór replay. EN-goldens onaangeroerd (afgedwongen door 2a).
3. **Demo** blijft Engels: `DemoScript` pint `LanguageLexicon.current = .en` tijdens playback (het script is timing-getuned; woordaantallen zijn load-bearing). NL-demo is toekomstwerk.
4. **simulator/** (Python): buiten scope; noteren in `tests/README.md` dat de simulator Engels-only is.

## Fase 6 — UI-lokalisatie (apart, lagere prioriteit; samenvattend)

- String Catalogs (`Localizable.xcstrings`; macOS 14.2 ondersteunt ze), `knownRegions: [en, nl]` in `project.yml`, permissiestrings via `InfoPlist.xcstrings`.
- Sweep van ~460 proza-literals in App/Views/ViewModels; het echte werk is geconcateneerde `Text(…) + Text(…)`-zinnen herschrijven naar één interpoleerbare key.
- `Nudge.displayName` (26 badges) en `FocusGoals` horen hier; let op: displayName voedt óók de review-prompt — de LLM blijft de *meeting-taal*-namen krijgen (lexicon), niet de UI-taal.
- UI-taal via het standaard macOS per-app-taalmechanisme, onafhankelijk van `meetingLanguage` (NL-meetings met EN-UI moet kunnen).

## Volgorde, shipbaarheid, risico's

| Fase | Los shipbaar | Poort |
|---|---|---|
| 0 Setting | Ja (slapend) | gate groen, no-op |
| 1 ASR | Ja | **v3-spike op echte NL-audio eerst**; en-cases ongewijzigd |
| 2 Lexicon | 2a ja (refactor); 2b met 5.2 | 2a: nul golden-diff; 2b: nl-golden |
| 3 LLM | Ja (na 2) | parse ≥9/10 op NL-reviews, 4b+9b |
| 4 Rubric | Ja | yamlcheck beide bestanden |
| 5 Tests | Landt met 1/2 | gate groen en+nl |
| 6 UI | Ja, later | screenshot-pass per view |

**Grootste risico's**: (1) v3-WER op echte NL-meetingaudio (FLEURS is voorgelezen) → spike vóór fase 2–4; (2) NL-kwaliteit van 4B-modellen → Engelse-labels-protocol + NL few-shot + 9B-aanbeveling; (3) golden-churn bij extractie → strikte tweetraps-fase 2; (4) Xander-voice-beschikbaarheid → runtime-SKIP; (5) EN-regressie: uitgesloten by construction (en houdt v2, LexiconEN is verbatim verplaatst, goldens ongewijzigd).

## Kritieke bestanden

- `MeetingCoach/MeetingCoach/Engine/AudioCaptureManager.swift` (en-US hardcodes :278/:740/:1094)
- `MeetingCoach/MeetingCoach/Engine/ParakeetTranscriber.swift` + `ParakeetDownloadState.swift` (v2→taalgestuurd)
- `MeetingCoach/MeetingCoach/Engine/TranscriptAnalysis.swift` + `Engine/Signals/*.swift` (lexicon-extractie)
- `MeetingCoach/MeetingCoach/Engine/PromptBuilder.swift`, `SemanticCoach.swift`, `SpeakerNameInference.swift`, `NoteDistiller.swift`, `DeterministicReview.swift`
- `MeetingCoach/MeetingCoach/Models/TranscriptSearch.swift`, `MeetingReview.swift` (alleen checken, niet wijzigen)
- `MeetingCoach/MeetingCoach/ViewModels/SettingsViewModel.swift`, `Views/GeneralSettingsView.swift`
- `MeetingCoach/MeetingCoach/Resources/default_rubric_nl.yaml` (nieuw)
- `tests/asr/`, `tests/nudges/`, `scripts/push-gate.sh`, `bench/backtest.sh`
