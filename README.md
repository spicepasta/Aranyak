# Aranyak

**A private journal that remembers for you — and answers from your own memory, entirely on your phone.**

---

## Mission

Most people's most personal thoughts — memories, appointments, fears, plans —
are exactly the data they should never have to hand to a cloud server. Aranyak
is a journaling app that lets you write freely and then *ask your own notes
questions*, with every word of indexing, search, and AI generation happening
on-device. Nothing leaves the phone.

The promise to the user is simple and absolute:

> Your memories never leave your device. The intelligence comes to your data,
> not the other way around.

## What it is

Aranyak has two modes that share one corpus of personal notes:

- **TELL** — you capture, by voice or text. Voice is the primary path: speak
  your day and it's transcribed to text **on-device**, so even the raw audio of
  your most private thoughts never leaves the phone. A fast, calm notes surface
  for journaling, plans, and fragments of thought.
- **ASK** — you ask. A chat that answers questions about your own life using
  *only* what you've written ("How have I been feeling lately?", "What did I
  plan for the trek?"), with every answer **grounded in and citing the specific
  notes it drew from**.

The reflective, witness-not-advisor tone is the product's soul: a quieter
mirror, not a coach.

## Core principles

1. **Privacy is the product, not a feature.** On-device by default. Any sync or
   backup is opt-in and end-to-end encrypted, with keys held in the Secure
   Enclave. We never design a feature that requires us to see the user's data.
2. **Grounded, not guessed.** Every ASK answer is built from retrieved notes and
   cites them conspicuously. The model references sources by ID; the app renders
   the real source text. We would rather say "I don't have a note about that"
   than invent.
3. **Quality and performance on a real phone.** The constraint is a single
   handheld device with finite memory, battery, and thermal budget. Every
   architecture choice is judged against that, not a datacenter.
4. **Calm by default.** The interface stays quiet so the writing and the
   reflection can be loud.

## How it works (high level)

```
speak ──▶ on-device transcription ──▶ note text
                                          │
write a note ──▶ embed + index (vector + keyword)  ──▶ on-device store
                                                          │
ask a question ──▶ hybrid retrieval (semantic + keyword) ─┘
                          │
                          ▼
              retrieved notes as grounded context
                          │
                          ▼
              on-device LLM composes a cited answer
```

- **Voice input**: speech is transcribed to text on-device (Apple's
  SpeechAnalyzer). The transcriber sits behind a swappable seam, so a
  higher-accuracy cloud option (e.g. Whisper / GPT-4o-transcribe via OpenRouter)
  could be added later strictly as an explicit, opt-in choice — never the
  default, since audio is the rawest personal data.
- **Storage**: notes persisted locally; vectors and a full-text index kept in
  sync as notes change.
- **Retrieval**: semantic (vector) search fused with keyword search so both
  "what I meant" and "the exact word I used" are findable.
- **Generation**: a small on-device language model writes the answer from the
  retrieved context and cites its sources.

### Looking ahead: images

Photos are part of memory too. The planned path keeps the privacy and grounding
model fully intact: when a note includes an image, an **on-device
vision-language model describes it to text at capture time**, and that
description flows through the same embed → index → cite pipeline — so images
become searchable and citable with no new cloud dependency and no change to how
ASK answers. True multimodal "ask about this photo" is a later step. (Runtime
note: the on-device model host already loads one heavy model at a time, so a
vision model at capture and the chat model at answer-time coexist by design.)

## Status

In progress. Notes persist in SwiftData with on-device voice input; notes are
chunked, embedded, and indexed for hybrid (vector + keyword) retrieval; ASK
generates grounded, cited answers on-device via Apple Foundation Models (with a
relevant-notes fallback when the model is unavailable); conversations persist in
the sidebar; and a Settings page manages the ASK model with on-device download.
The all-Apple stack (Foundation Models + NLEmbedding) is the current baseline,
swappable for Gemma if quality doesn't hold up. This README is the north star we
refine as we go; the roadmap tracks the path.

## Non-goals (for now)

- No accounts, no server, no cloud inference.
- No social/sharing features.
- Not a general-purpose chatbot — ASK answers from the user's own notes (and
  general world knowledge for non-personal questions), never inventing personal facts.

## Development notes (for contributors / agents)

- **Build (CLI):** `xcode-select` points at Command Line Tools, so override:
  `export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer` then
  `xcodebuild -project Aranyak.xcodeproj -scheme Aranyak -destination "platform=iOS Simulator,name=iPhone 17" -configuration Debug build`.
  Only iPhone 17-series simulators are installed (deployment target iOS 26.5).
  The `.xcodeproj` uses a file-system-synchronized group — new `.swift` files
  under `Aranyak/Aranyak/` are auto-included (no pbxproj edits).
- **Swift packages:** GRDB (FTS5 + vector store), `mlx-swift-examples`
  (`MLXLLM`, `MLXLMCommon`, `MLXEmbedders`). WhisperKit is **optional** — add
  `github.com/argmaxinc/WhisperKit` and link `WhisperKit` to enable better voice;
  the engine is behind `#if canImport(WhisperKit)` with an Apple fallback.
- **MLX is device-only at runtime** — it aborts on the simulator (no GPU), so the
  MLX LLM + bge embeddings are guarded with `#if targetEnvironment(simulator)`
  and fall back; **Foundation Models** also only runs on device. So generation /
  bge / FM features can only be *runtime*-verified on a real iPhone; the sim is
  build + launch + Apple-fallback only.
- **Metal Toolchain:** linking MLX makes CLI builds need it
  (`xcodebuild -downloadComponent MetalToolchain`), else `cannot execute tool 'metal'`.
- **Models download at runtime** from Hugging Face by repo id (not bundled);
  switching the embedding model auto-triggers a full re-index (stamped in the index).
- **Pre-1.0 store:** an incompatible SwiftData schema **self-heals by wiping +
  re-seeding** the local store (no `SchemaMigrationPlan` yet) — fine while data
  is disposable; replace before real users.
- **Entitlements:** increased-memory / extended-virtual-addressing need a *paid*
  Apple Developer account (personal teams can't get them) for 3GB+ models.
- See `ROADMAP.md` (vision + north star) and `TODO.md` (prioritized next steps).
