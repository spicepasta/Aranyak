# Aranyak

A private journal for iOS that you can ask questions. Write or speak notes,
then ask things like "what did I plan for the trek?" or "how have I been
feeling lately?" and get an answer built from your own notes, with the notes
it used cited underneath. By default everything (transcription, indexing,
search and the language model) runs on the phone.

<img src="screenshots/tell-mode-home.png" alt="Notes home screen" width="300">

## Two modes

- **Tell**: capture notes by voice or text. Voice is transcribed on-device.
- **Ask**: a chat that answers from your notes and cites them, or answers
  generally when no note is relevant. Conversations are kept in a sidebar.

## How Ask works

```
note saved -> chunked -> embedded -> vector store + FTS5 keyword index  (SQLite, GRDB)

question -> vector search + BM25 keyword search
         -> reciprocal rank fusion
         -> relevance gate
         -> prompt with numbered passages
         -> model answers, citing [n]
         -> citation parser maps [n] back to real notes
```

A few decisions that took some iteration:

- **Hybrid retrieval.** Vector search finds what you meant; keyword search
  finds the exact word you used. The two rankings are merged with reciprocal
  rank fusion (`Retriever.swift`).
- **A relative relevance gate.** A fixed cosine cutoff didn't work: Apple's
  sentence embeddings put almost everything between about 0.3 and 0.5, so any
  threshold let everything through or nothing. A note now counts as relevant
  only if it stands out from the other notes' scores for the same question
  (mean + 1 standard deviation). If nothing stands out, Ask answers generally
  instead of citing a weak match (`RelevanceGate.swift`).
- **Citations the model can't fake.** The model only refers to passages by
  number. `CitationParser.swift` maps each number to the passage it was
  given and drops any that don't resolve, so the app always shows the real
  note text, never a quote the model wrote.
- **Focused vs broad questions.** "What's my packing list?" should use a
  couple of notes; "what do you know about me?" should look across the whole
  journal. A simple classifier picks the retrieval width (`QueryScope.swift`).

## Models

Generation sits behind one `InferenceEngine` protocol with three backends:

| Backend | Where it runs | Notes |
|---|---|---|
| Apple Foundation Models | on-device | default; no download |
| MLX (Gemma 3n E2B, Qwen3 1.7B / 4B, Qwen2.5 3B) | on-device | downloaded from Hugging Face in Settings |
| OpenAI | cloud | opt-in only; key stored in the Keychain |

Embeddings come from Apple's `NLContextualEmbedding`, with an MLX embedding
model or OpenAI as alternatives. Changing the embedding model re-indexes all
notes. Transcription uses Apple's speech APIs, with WhisperKit or OpenAI as
optional engines.

The agent can also act: tools create tasks, log habits and add calendar
events (`AgentTools.swift`). It never writes journal notes; those stay
written by you.

## Evaluating retrieval

`EvalHarness.swift` runs a fixed set of (question, expected note) cases
against the retriever and reports recall@k and MRR. It runs from Settings in
debug builds. The cases currently target the seeded sample notes.

## Status

Working: notes, voice capture, indexing, hybrid retrieval, cited answers,
conversation history, model management and agent tools.

The open problem is answer quality. Small on-device models are fast and
private, but their replies are noticeably weaker than a large cloud model's:
they can drift off the question or sound generic. The current work is on
prompting, a lightweight router that picks a retrieval plan per question, and
a larger labelled eval set to measure changes.

## Building

Xcode 26, iOS 26.5 deployment target.

```bash
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
xcodebuild -project Aranyak.xcodeproj -scheme Aranyak \
  -destination "platform=iOS Simulator,name=iPhone 17" build
```

- Packages: GRDB (SQLite, FTS5) and mlx-swift-examples. WhisperKit is
  optional and compiled in only if the package is added.
- MLX and Foundation Models only run on a real device. On the simulator the
  app builds and runs with the Apple fallbacks, so generation has to be
  tested on an iPhone.
- Linking MLX needs Xcode's Metal toolchain:
  `xcodebuild -downloadComponent MetalToolchain`.
- Models above about 3 GB need the increased-memory entitlement, which
  requires a paid Apple Developer account.
