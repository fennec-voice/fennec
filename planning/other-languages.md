# Training in other languages

Plan, 2026-12-15. Status: proposed, awaiting the owner's approval. Revised
after the reviews on PR #43.

Fennec hears other languages, tunes them with a voice test and keeps their
dictations, but it trains in English only; every project blocks other
languages on purpose. This plan lifts those blocks for **any language a
training base hears**, one language per model. Bulgarian is the first the
owner will use, and below it is only ever an example: nothing in the code
may be specific to it.

## Decided

All decided by the owner on 2026-12-15.

- **One language per model.** A training run, a server session and a model
  package each have exactly one language. The speaker's own model hears only
  its language. **Mixed** dictations train nothing for now and stay For
  training later. Why: a model that focuses on one language should hear it
  better, and the best English bases don't need to hear other languages.
  This is a judgement, not yet backed by evidence.
- **Generic.** Every solution fits any non-English language: no lists,
  prompts, rules or tests that work only for Bulgarian or only for Cyrillic.
- **Scores per language.** Each language has its own scores, Models table,
  Tune and suggestions. One language's dictations never count in another's
  scores, and are never sent to another's models.
- **One export with every language.** Export for training… writes every
  language that can be trained. The command line picks one with `--language`.
  The latest export stays the whole dataset.
- **One server session at a time.** Each session is in one language. A
  second language starts once the first session has been collected and
  deleted. The server's one-session rule doesn't change.
- **Training sentences in every language,** written by the combining LLM the
  same way Tune's voice test writes another language's phrases.
- **30 minutes of speech is enough to train,** in every language. This is
  the same mark English's speech card uses ("19 of 30 min").
  - On 2026-12-15 this Mac had 2.9 minutes of approved Bulgarian For
    training, against 7.1 hours of English.
  - One round of PR 0's training sentences (about 30 minutes) reaches the
    mark on its own.
  - The held-out comparison still needs ordinary dictations in the language,
    since training speech is never held out. So the live check in PR 4 waits
    for enough real dictations, not only training speech.
- **No non-commercial licences.** Every model and tool the trainer uses,
  weights included, is MIT, Apache-2.0, BSD or similar.

- **Whisper large-v3 is the base for Bulgarian.** On the owner's first 160
  Bulgarian training takes (2026-12-15, base models before training, run
  with MLX), large-v3 got 60% of words wrong and large-v3-turbo 84%; large-v3
  was better on 72 takes, turbo on 50. PRs 2 and 3 offer it first for another
  language; another language is measured the same way before its default is
  chosen.
- **Training sentences may mix grammatical genders.** The LLM-written
  sentences can use both masculine and feminine first-person forms; the
  owner thinks training on both helps.

## Which languages can be trained

A language can be trained when all three hold:

- it is one of the speaker's languages;
- a training base hears it;
- it is written with spaces between words.

The app already leaves out Japanese, Chinese, Thai, Lao, Khmer, Burmese and
Tibetan (`Language.unspaced`), because word error rate can't rank them. The
trainer's WER and split have the same limit, so the trainer refuses them
too.

- **Which bases hear which languages** is in the trainer (`models.py`).
  Whisper hears its full language list. Voxtral Mini 3B hears the eight on
  Mistral's model card: en, es, fr, pt, hi, de, nl, it. That leaves out
  Bulgarian, for example.
- **The app knows offline.** It reads the same list from its catalog
  entries for those bases, which already list the languages each hears.
  Settings offers every language any cloud model hears; a language no
  training base hears is kept and tuned as today, but never offered for
  training.
- **If the app and the trainer disagree,** the trainer's refusal
  (`unsupported_language`) is what the speaker sees.

## Where things stand

### What blocks other languages on purpose

| Project | Where | What |
|---|---|---|
| App | `Store.swift` `Recording.trains`; spec › Dictations › Use | A dictation not heard as English is For training later: never trained on, scored, exported or sent |
| App | `Models.swift` (the speaker's models) | The speaker's own models are set to English in code (`languages = nil`) |
| App | `Train.swift`, `Server.swift` `SessionManifest.build` | A session's language is always `en` (the parameter exists, but no caller passes it) |
| App | spec › Dictations out, Fine-tuned models in | The export and the package have no language |
| App | `Dictation.swift` `transcribe` | The language defaults to English; the held-out comparison never passes one |
| App | `Tune.swift` | A tune on past dictations asks every model in English |
| Server | `convex/training.ts` `trainsLanguage` | Go refuses a session that isn't English (`unsupported_language`); review still works |
| Server | `convex/training.ts` (the dataset body) | Sends `language: "en"` to the trainer |
| Trainer | `server.py` `/dataset` | Refuses any `language` but `en` |
| Trainer | `finetune.py`, `models.py` | Whisper's prefix tokens and Voxtral's transcription request are set to English, in training and scoring |

### What would go wrong if only the blocks were removed

1. **Long takes are dropped or cut wrongly.** `align.py` splits Whisper
   training takes over 30 seconds with `facebook/wav2vec2-base-960h`, whose
   alphabet is A–Z.
   - A word with no A–Z letters is skipped. A take written all in another
     script fails to align and is left out, with no error.
   - A take with a few Latin words (a brand, a name) can still be cut
     between them. The words between them then land in the wrong piece, so
     audio and text no longer match.
2. **The scores hide mistakes.** Scoring uses Whisper's
   `EnglishTextNormalizer`, which strips diacritics and combining marks.
   Checked on 2026-12-15: "Здравей" becomes "здравеи", so a й/и mistake
   vanishes. The same happens to any language that marks meaning with
   diacritics (č/c, ő/o, Hindi vowel signs). The best epoch is chosen on
   that WER.
3. **The split is English-only.** The trainer's split, and the app's copy of
   it (`TrainerSplit.swift`), use the English normalizer. The app's copy
   also only counts texts in Latin characters. So a model in another
   language that was imported from the command line would never have
   held-out dictations.
4. **Scores mix languages.** `scores` follows `trains` (`Store.swift:57-61`),
   and nothing filters by language. Lifting the gate alone would put
   another language's dictations into all of these:
   - Home and Models' English table;
   - Words you had to fix;
   - the `dictation_wer` hints the combining LLM gets, and consensus's
     tie-break;
   - Tune on past dictations, which would ask them in English;
   - the Train suggestion.
5. **The held-out comparison is English-only.** It runs the speaker's model
   with no language, which defaults to English. Held-out dictations are
   found by date and cached by text alone.
6. **The command line can resume the wrong adapter.** Adapters are keyed
   by base and name, and resuming checks only the export's SHA256. A
   multilingual export has the same SHA256 for every language.
7. **The server's word marks break on decomposed text.** `flags.ts`'s word
   pattern has no `\p{M}`. A decomposed `й` (и + a combining breve) splits
   the word in two, and the page's marks land on the wrong letters.
   Languages missing from its script table are assumed to be Latin, so
   Tajik's Cyrillic takes would start as Left out.
8. **Training speech may have no processed audio,** and the command-line
   trainer skips takes without it. A kept sentence makes none, export copies
   only what exists, and only a server session makes the missing audio.
   This already happens to English today.

### Already in place

- Every recording stores its language. Another language's dictations are
  kept with their audio, so they become training data once this lands.
- The catalog lists the languages each model hears, and Models has a table
  per language for cloud models.
- The server's manifest accepts any language code, and both contracts
  already have `unsupported_language`.
- The app-facing server API already carries a session's language. It passes
  the package's manifest through without reading it, so the app–server
  contract stays format 1.

## The work

Five pull requests. Each format change updates its owning spec and both
sides in the same PR, as AGENTS.md requires.

### PR 0: App, training speech in every language

Owned spec: `fennec-mac/docs/spec.md` › Record training speech.

Speech in a new language is what's scarce, so this comes first. Takes
recorded before PR 4 wait as For training later and lose nothing.

- **Record training speech is for one of the speaker's languages that can
  be trained.** With more than one, it asks which (English first). English
  keeps the bundled `training-set.json`. Mixed has no training sentences.
- **Another language's training sentences are written once by the
  combining LLM**, its own set apart from the voice test's:
  - a bundled prompt beside `prompts/voice-test-phrases.md`, with the
    language's name and `training-set.json` as the example;
  - the example's 160 sentences in its eight categories, Harvard included
    (`harvard` 50, `request` 20, `numbers` 20, `short` 20, `follow_up` 15,
    `question` 15, `prose` 12, `long` 8). For Harvard it asks for
    phonetically varied sentences in the language, written for it rather
    than translated;
  - written in several requests, one per category or a few categories at
    once, to stay within the combining route's output limit;
  - checked row by row like `TestPhrase.written` (a function of its own,
    with the training set's count and categories);
  - kept when at least 120 distinct sentences pass, with every category
    represented. Otherwise it counts as failed and can be tried again.
- **No sentence repeats a voice test phrase** in that language,
  as compared after normalizing. Whichever set is written second gets the
  other as phrases to avoid and is checked against it.
- **Rounds, counts and readiness are per language.** The training round
  preference is keyed by language. Takes are counted against that
  language's set. The speech card shows each language's minutes. It says
  "Enough speech to train?" only for languages that can be trained today.
  Until PR 4, another language's minutes show as waiting for training. The
  spec's "training speech are English" changes to "in its set's language".
- **A kept take's recording has its set's language.** Otherwise it is what
  it is today: Training speech, approved, For training.
- **Export makes missing processed audio** for training speech, so a take
  recorded and exported is never skipped by the trainer. The export still
  never changes the app's data in any other way.
- **Tests:**
  - sentences are written once and reused;
  - a short or bad answer counts as failed;
  - the sets don't overlap, whichever was written first;
  - takes carry their language, and rounds and counts are per language;
  - recording → export → `export.read` keeps the take on a fresh store;
  - the gallery shows the screens in another language.

### PR 1: Trainer, training in a language (internal)

Owned doc: `fennec-trainer/docs/fine-tuning.md`. No format, CLI or API
changes; the public pieces come in PRs 2 and 3.

- **Each base lists the languages it hears** (`models.py`), as above.
  Unspaced languages are excluded.
- **A language parameter runs through training and scoring:** Whisper's
  prefix tokens, Voxtral's transcription request, and base, dev and
  held-out scoring.
- **No aligner outside English for now** (decided 2026-12-15, after the
  first Bulgarian session had only two takes over 30 s). In any other
  language, every Whisper training take over 30 seconds is left out and counted
  under `long_unsplittable`, never cut. A permissive multilingual aligner
  (Whisper's own timestamps as stable-ts's `align` does, MIT; or an
  Apache-2.0 CTC model per language) comes once there are enough long takes
  to choose one on.
- **A normalizer for each language.**
  - English keeps `EnglishTextNormalizer`.
  - Every other language: NFC first, then Whisper's
    `BasicTextNormalizer(preserve_marks=True)`. It lowercases and removes
    punctuation but keeps letters and combining marks. Checked on
    2026-12-15: й, č and Hindi vowel signs survive. Without
    `preserve_marks`, की becomes क.
  - Outside English, spelled-out numbers are not turned into digits, so a
    number said as words counts as a mistake. Recorded as a known limit.
  - The same normalizer is used for WER, the split's text hash and finding
    near-duplicates.
- **Tests:**
  - another language's long Whisper takes are left out and counted, never
    cut (Voxtral trains on long takes whole, as in English);
  - the take's language reaches Whisper's and Voxtral's requests;
  - normalizing keeps diacritics and marks, composed and decomposed;
  - an unspaced language is refused.

### PR 2: Formats, export and package (app + trainer)

Owned spec: `fennec-mac/docs/spec.md` › Exchange with fennec-trainer.

- **Training export, format 2:**
  - each dictation has `language`; older `respeaks` clips inherit their
    parent's;
  - every language that can be trained is exported, and Mixed dictations
    are not;
  - the trainer reads format 1 as all English, and format 2.
- **`fennec-train <base> <export> --name NAME [--language xx]`.**
  - It defaults to `en`.
  - Other languages' dictations are filtered out before splitting or
    uploading, and counted.
  - A language the base doesn't hear is refused.
  - The language is part of an adapter's identity: resuming refuses an
    adapter of another language, and adapters from before this count as
    English.
- **Model package, format 2,** adds `language`. Older apps keep working:
  - An English package is still written as format 1, exactly as today.
  - Format 2 is written only for other languages, which need the new app
    anyway.
  - The app reads both, format 1 as English.
- **The app imports a package for its language only:**
  - The speaker's model's catalog entry gets `languages: [its language]`,
    replacing today's English-only line in `Models.swift`.
  - The app refuses a package whose base doesn't hear its language, or
    whose language is unspaced.
- **Held-out comparison in the model's language:**
  - The app finds held-out dictations only among those in the model's
    language.
  - It keys its cache of slices by language and text.
  - It runs the model in the recording's language; the English default on
    that path goes.
- **Tests:**
  - export round trip with two languages;
  - resume refused across languages;
  - an English and an other-language package installed side by side, each
    compared only on its own language's held-out dictations.

### PR 3: Trainer and server, training a session's language

Owned docs: `fennec-trainer/docs/fine-tuning.md` › The server interface,
and `fennec-server/docs/spec.md` › Training. The trainer's interface keeps
format 1: a language it used to refuse is now accepted, and a refusal it
already had (`unsupported_language`) now also covers a base. The fake
trainer and both projects change together.

- **Trainer:**
  - `PUT .../dataset` accepts a language some base trains in, and keeps it
    with the frozen dataset and `takes.json`.
  - `PUT /v1/runs` refuses a base that doesn't train in the dataset's
    language before any GPU starts.
- **Server:**
  - Its own list of the bases (`BASE_INFO`, with labels and time limits)
    also lists the languages each trains in, as the app's catalog does.
    (Changed from the first draft, where the trainer's health call listed
    them and an action stored them: the server already keeps its own copy
    of the bases, and the trainer refuses anything its list doesn't have,
    so no contract change or stored copy is needed.)
  - Go offers and accepts only the bases that train in the session's
    language, before reserving money.
  - The dataset body sends the session's language.
  - Run names in another language start with its code (`bg-v1`), so they
    never read as English ones.
  - The Train page names the language ("Train in Bulgarian").
- **Server review page:**
  - Words include combining marks (`\p{M}`), and text is NFC-normalized
    for comparing. Offsets stay those of the original text, so marks land
    on the right letters.
  - The script table lists every language Fennec hears that isn't written
    in Latin letters (the catalog's and Whisper's, Tajik among them), so
    Latin stays the right default for any other.
- **The app–server API stays format 1:** it already carries the session's
  language, and passes the package through without reading it.
- **Tests:**
  - a session in another language trains end to end against the fake
    trainer;
  - an unsupported base or language is refused at Go, `/dataset` and
    `/runs`;
  - composed and decomposed text marks the same word.

### PR 4: App, every language trains and scores on its own

Owned spec: `fennec-mac/docs/spec.md`. Split in three, 2026-12-15:

- **4a:** Use, scores per language, hints, Tune on past dictations,
  suggestions and the speech card.
- **4b:** the Swift split for every language, and the language codes.
- **4c:** the Training page's server session in a language, then the live
  check.
  Its session language is kept with its `client_id`, and a package in another
  language is refused.

- **`TrainerSplit.swift` follows the trainer's split for every language,**
  with the new normalizer and test vectors shared by both projects in
  several scripts. A text the port can't handle exactly gets no held-out
  rule, and the model is left without held-out dictations from it, rather
  than guessing. (Moved from PR 2: until this PR only English dictations
  score, so another language's split has nothing to find.)
- **Language codes that differ between lists.** Some cloud models list
  Norwegian Bokmål as `nb` and Javanese as `jv`, where Whisper (and so the
  trainer and the server) says `no` and `jw`. A dictation's code is matched
  to the trainer's in one place, so these languages can be trained too.
- **Use:** a dictation in a language that can be trained is For training.
  Mixed, and a language no base hears, stay For training later.
- **What trains and what scores are separate, and scores are per
  language:**
  - Models' table for each language gets that language's dictation scores
    and its own model, marked Yours. Use turns it on for that language only.
  - Combining's `dictation_wer` hints and consensus's tie-break use scores
    in the dictation's language.
  - Words you had to fix and Dictations' figures follow each dictation's
    language.
  - Tune on past dictations opens to any language that can be trained, using
    only that language's dictations, asked in that language.
  - Suggestions are worked out per language: the newest model, the minutes
    since it, and when to retrain.
  - Home stays English for now; a Home for each language is a later design.
- **Training page:**
  - With more than one language that can be trained, the server card has a
    **Language** pop-up (English first). Start sends only that language's
    dictations, as a session in that language.
  - The language is stored with the session's `client_id` before uploads,
    reused on every retry, and checked against the session and the
    packages the server returns.
  - A second language waits until the first session has been collected and
    deleted, and the card says so.
  - Export for training… doesn't change: one export, every language.
- **The spec's Languages section:**
  - "the speaker's own are shared by every language" becomes local models
    only;
  - the "English only for now" bullet is replaced by the rules above.
- **Tests:**
  - a dictation in one language never reaches another's scores, Tune batch,
    estimate, hints or suggestion;
  - a server session in another language survives a lost reply.
- **Acceptance criteria and a live check** with the owner's voice in a
  second language (Bulgarian):
  - train through the server and through the command line;
  - import;
  - confirm the model runs only on that language;
  - compare its held-out WER with the cloud models in that language's table.

## Order

1. **PR 0 first,** so speech in new languages can be collected while the
   rest is built.
2. **Spike** in `local-wip/`: done 2026-12-15. The bases were scored on the
   owner's Bulgarian training takes (large-v3 chosen, above). The aligner
   wasn't tried: there were too few long takes, so they are left out instead.
   A published Bulgarian benchmark gives stock turbo 17.2% WER
   (sakelariev/bg-parliament-asr-bench), far below the owner's 84%.
3. **PR 1** (trainer internals).
4. **PR 2** and **PR 3,** both after PR 1; they don't depend on each other.
5. **PR 4,** after PR 2 and PR 3.

## Open questions

1. **Mixed dictations:** is a later experiment (one model on a mix) worth
   tracking in the roadmap?
