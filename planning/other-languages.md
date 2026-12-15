# Training in other languages

Plan, 2026-12-15. Status: proposed, awaiting the owner's approval.

Fennec hears other languages (Bulgarian first), tunes them with a voice test
and keeps their dictations, but it trains in English only. Every project
blocks other languages on purpose. This plan lifts those blocks, one language
per model.

## Decision

**A fine-tuned model is trained on one language and used for that language
only.** There are no mixed-language models. The owner chose this on
2026-12-15, by judgement rather than evidence. Two reasons:

- a model that focuses on one language should hear it better;
- the best English bases don't need to hear Bulgarian at all.

What follows from it:

- A training run, a server session and a model package each have exactly one
  language.
- The app uses the speaker's own model only on dictations in its language. An
  English model never hears a Bulgarian dictation, and the reverse is true too.
- **Mixed** dictations train nothing for now. They stay For training later.
  Whether a mix gets its own model can be decided once there is evidence.

## Where things stand

### What blocks other languages on purpose

| Project | Where | What |
|---|---|---|
| App | `fennec-mac/docs/spec.md` › Dictations › Use | A dictation not heard as English is For training later: never exported, never sent to a server, never counted as training speech |
| App | `Server.swift` `SessionManifest.build` | A session's language is always `en` |
| App | spec › Dictations out | The export manifest has no language |
| App | spec › Fine-tuned models in | The package has no language. Spec › Languages: "the speaker's own are shared by every language" |
| Server | `convex/training.ts` `trainsLanguage` | Go refuses a session that isn't English (`unsupported_language`); review still works |
| Server | `convex/training.ts` (the dataset body) | Sends `language: "en"` to the trainer |
| Trainer | `server.py` `/dataset` | Refuses any `language` but `en` |
| Trainer | `finetune.py`, `models.py` | Whisper's prefix tokens and Voxtral's transcription request are set to English, in training and in scoring |

### What would break without an error if only the blocks were removed

1. **Long takes are dropped.** `align.py` splits takes over 30 seconds for
   Whisper with `facebook/wav2vec2-base-960h`, whose alphabet is A–Z.
   Cyrillic words have no letters it knows, so they are skipped, the
   alignment fails and the take is left out. Every Bulgarian take over
   30 seconds would leave Whisper training without an error.
2. **The scores hide mistakes.** `evaluate.py` scores with Whisper's
   `EnglishTextNormalizer`, which strips diacritics. Checked on 2026-12-15:
   "Здравей" becomes "здравеи" and "Йордан" becomes "иордан". A й/и mistake
   (мой/мои) disappears from dev and held-out WER, and the best epoch is
   chosen on that WER.
3. **CLI models get no held-out dictations in the app.** The app's copy of
   the trainer's split (`TrainerSplit.swift`) only counts texts made of Latin
   characters, and normalizes them the English way. So a Bulgarian model
   imported from the command line would never have held-out dictations to be
   scored on.
4. **Base models.**
   - Voxtral Mini 3B (2507) supports 8 languages according to third-party
     model pages, but not Bulgarian as far as is known. Mistral's own list
     wasn't found; confirm it in the model card before shipping.
   - Whisper large-v3 hears Bulgarian. Zero-shot CER is about 4% on FLEURS and
     Common Voice (BuzzASR's model card), and a vendor gives about 15% WER on
     FLEURS.
   - No published zero-shot score for large-v3-turbo in Bulgarian was found.
     Turbo is generally weaker on less common languages.

### Already in place

- Every recording stores its language.
- Bulgarian dictations are kept with their audio, so they become training
  data as soon as this lands.
- The catalog lists the languages each model hears (`Catalog.swift`,
  `languages`), and Models shows a table per language.
- The server's manifest takes any language code (`validate.ts`). It flags
  takes in another script (`flags.ts`, which knows `bg`), and
  `unsupported_language` already exists in both contracts.

## The work

Five pull requests. Each format change updates its owning spec and both
sides in the same PR, as AGENTS.md requires.

### PR 0: App, training speech in every language

Owned spec: `fennec-mac/docs/spec.md` › Record training speech.

The scarce part is Bulgarian speech, so this comes first. Takes recorded
before the later PRs land wait as For training later and lose nothing.

- **Every language gets a set of training sentences to record,** not only
  English. Record training speech asks which of the speaker's languages to
  record when there is more than one, English first.
- **The sentences are written by the combining LLM,** the same way Tune's
  voice test writes another language's phrases:
  - one request, the first time that language's training speech opens;
  - with a bundled prompt next to `prompts/voice-test-phrases.md`, the
    language's name and English's `training-set.json` as the example;
  - 160 sentences in the same categories, written in the language rather
    than translated;
  - checked the way `TestPhrase.written` checks a voice test's phrases;
  - saved, and never written again for that language.
- **No overlap with the voice test:** the request gets that language's
  voice test phrases, when they exist, to avoid. The result is checked so
  that no sentence repeats one of them.
- **English keeps the bundled `training-set.json`.** Mixed gets no training
  sentences, since no model trains on a mix.
- **A kept take's recording has the set's language,** and otherwise is what
  it is today: Training speech, approved, For training. Its use follows
  PR 4: For training later until then.
- **The speech card counts each language's speech separately,** so "Enough
  speech to train?" is answered per language.
- **Tests:**
  - a language's sentences are written once and reused;
  - a bad answer counts as failed;
  - takes carry the language;
  - the card counts per language;
  - the gallery shows the screens in Bulgarian.

### PR 1: Trainer, training in a language

Owned doc: `fennec-trainer/docs/fine-tuning.md`.

- **Each base lists the languages it hears** (`models.py`), using Whisper's
  language list and Voxtral's officially supported languages.
  `fennec-train` and `/dataset` refuse a language the base doesn't hear
  (`unsupported_language`).
- **The run's language is set everywhere `en` is today**: Whisper's prefix
  tokens, Voxtral's transcription request, base and dev/held-out scoring.
- **A multilingual aligner for long takes, under a permissive licence**
  (MIT, Apache-2.0 or BSD for both the code and the weights). Fennec is open
  source and a paid hosted service is planned, so it must not depend on a
  non-commercial licence, which would be easy to forget. That rules out
  Meta's MMS aligner (CC-BY-NC).

  Candidates, chosen by testing on real Bulgarian takes:
  - Whisper itself (MIT), aligning the known text with its cross-attention
    timestamps, as stable-ts's `align` does (MIT). It covers every language
    Whisper hears, with no second model.
  - A per-language CTC model with an Apache-2.0 licence, such as a
    wav2vec2-XLSR fine-tune for the language, pinned like today's.

  Check the licence of the weights, not only the code. English keeps
  today's aligner unless the new one does as well on the English proofs.
- **A normalizer for each language.** English keeps `EnglishTextNormalizer`.
  Other languages get Whisper's `BasicTextNormalizer` without diacritic
  stripping (lowercase, punctuation removed, letters such as й and ё kept).
  Spelled-out numbers are not joined into digits outside English, so a
  number said as words counts as a mistake. Accept this for now and record
  it as a known limit.
- **The export reads each dictation's `language`** (see PR 2) and trains on
  only one: `fennec-train <base> <export> --language bg`. It defaults to
  `en`, and a dictation in another language is skipped and counted.
- **The adapter's and the package's manifests record the language.**
- **Tests:**
  - a Cyrillic take over 30 seconds splits;
  - normalization keeps й;
  - a language the base doesn't hear is refused;
  - the `/dataset` contract accepts `bg`.

### PR 2: Formats, export and package (app + trainer)

Owned spec: `fennec-mac/docs/spec.md` › Exchange with fennec-trainer.

- **Training export, format 2:**
  - each dictation has `language` (an ISO 639-1 code);
  - Mixed dictations are not exported;
  - Export for training… exports every language the speaker trains in, and
    the trainer picks one with `--language`.

  The trainer reads both format 1 (all `en`) and format 2.
- **Model package, format 2:** adds `"language": "bg"`.
  - The app imports format 1 as `en`.
  - The app's catalog entry for a speaker's model gets `languages: [its
    language]`, so `hears(_:)` already sends it only that language's
    dictations.
  - It needs a base that hears that language, and the app refuses a package
    whose base's catalog entry doesn't.
- **`TrainerSplit.swift` follows the trainer's split for every language,**
  including the normalizer, with shared test vectors in both projects. This
  lets a CLI-imported Bulgarian model find its held-out dictations. If the
  rule can't be ported reliably for a script, that language's CLI models get
  no held-out dictations: say so instead of guessing.
- These are only the format changes, with no UI. The app still marks other
  languages as For training later until PR 4.

### PR 3: Server, a session in any language the trainer trains

Owned spec: `fennec-server/docs/spec.md`.

- **`trainsLanguage` asks the trainer which languages each base hears,** or
  reads the list once from `/v1/health`, so the server never keeps its own
  copy.
  - Go offers only the bases that hear the session's language.
  - Voxtral is hidden for Bulgarian unless the check in Where things stand
    shows it hears it.
- **The dataset body sends the session's language** instead of `en`.
- **The page:**
  - The Train tab names the language ("Train a Bulgarian model").
  - The other-language filter already works for any language.
- **The model it hands to the app** carries the package's language
  (format 2).
- **The trainer API's format number:** does the base list in health, or the
  refusal codes, change the contract? Decide in this PR and bump it if so.

### PR 4: App, one session and one model per language

Owned spec: `fennec-mac/docs/spec.md`.

- **Use:** a dictation in a language the trainer trains is For training, not
  For training later. Mixed stays For training later.
- **Training page:**
  - With more than one language, the server card and Export pick a
    **Language** (the speaker's languages that have dictations For
    training, English first).
  - "Start training on your server" sends that language's dictations only,
    as a session in that language. The server holds one session at a time,
    so a second language waits until the first is finished, as today.
- **Models:**
  - The speaker's own model appears only in its language's table, marked
    Yours.
  - It is scored only on held-out dictations in its language.
  - Use turns it on for that language only.
- **The spec's Languages section:**
  - "Local models and the speaker's own are shared by every language"
    becomes local models only.
  - The "English only for now" bullet goes.
- **Acceptance criteria and a live check:**
  - train a Bulgarian model on the owner's Bulgarian dictations, through the
    server and through the CLI;
  - import it;
  - confirm it runs only on Bulgarian dictations;
  - compare its held-out WER with the cloud models in the Bulgarian table.

  This changes how Fennec hears the owner's voice, so it needs live evidence
  with that voice.

## Order and size

PR 0 first, so Bulgarian speech can be collected while the rest is built.
PR 1 can be tested on its own with a hand-made Bulgarian export. PR 2 is
needed by both PR 3 and PR 4. PR 3 and PR 4 can then run in parallel.

Before PR 1, a short spike in `local-wip/`:

- run the candidate aligners on 5–10 real Bulgarian takes over 30 s;
- score whisper-large-v3 and turbo zero-shot on the owner's Bulgarian
  dictations, to choose the default base for Bulgarian.

## Decided

- **One language per model** (2026-12-15, above).
- **No non-commercial licences** (2026-12-15): every model and tool the
  trainer uses is MIT, Apache-2.0, BSD or similar, weights included.
- **Training sentences in every language** (2026-12-15), written by the
  combining LLM as the voice test's phrases are (PR 0).

## Open questions

1. **How much Bulgarian is enough?** This Mac on 2026-12-15 had:
   - 12 approved Bulgarian dictations For training (2.9 min), plus 33 left
     out (5.0 min), none over 30 s;
   - 992 English dictations (7.1 h).

   PR 0's 160 sentences add about 30 minutes. Is the minimum the same as
   English's?
2. **Mixed dictations:** is a later experiment (one model on a mix) worth
   tracking in the roadmap?
