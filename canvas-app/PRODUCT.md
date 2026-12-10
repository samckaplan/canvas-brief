# Product

<!-- impeccable:product-schema 1 -->

## Platform

ios

## Stack

Rust core + native SwiftUI shell (user asked for "Rust based, as good as possible").
- `core/` — Rust crate `canvas_core` exposed to Swift through UniFFI: encrypted vault (AES-256-GCM), on-device de-identification/re-identification, task store and change engine (apply AI ops, fuzzy dedupe, undo).
- `ios/` — SwiftUI app, iOS 26+: on-device speech (SpeechAnalyzer), OpenRouter client, Apple on-device model (FoundationModels), Canvas LMS + MCP (Streamable HTTP) clients, Keychain, Face ID lock.

## Users

The owner of the phone (inferred: a student whose coursework lives in Canvas LMS) who thinks out loud. They talk for minutes at a time while walking, commuting or lying in bed, and want every obligation they mention to land in one trustworthy master to-do list without typing.

## Product Purpose

Talk freely; the app transcribes locally, pulls out every task, merges it with what is already on the list (same task mentioned twice becomes one task, "done with X" completes X), and cross-references Canvas assignments so spoken school work links to the real assignment and due date. Success: after a 5-minute ramble the list is correct with zero manual edits, and nothing identifying ever reached an AI provider.

## Positioning

Voice brain-dump to one merged list, with privacy enforced on the device: speech never leaves the phone, identifiers (names, phones, emails, addresses, IDs) are replaced with tokens before any model call and restored locally, cloud calls route only to zero-data-retention providers, and an on-device model mode sends nothing at all.

## Operating Context

- One-handed, phone, often walking; sessions are long monologues, not commands.
- The app is a hub: Canvas LMS, Apple Reminders, Apple Calendar (which also carries Google Calendar and Notion Calendar accounts added in iOS Settings), Notion databases, Google Tasks, and any remote MCP server.
- Canvas LMS (Instructure) is the source of assignments: direct REST with a personal access token, or a remote Canvas MCP server over Streamable HTTP (e.g. github.com/boyuchengz/canvas-mcp; github.com/vishalsachdev/canvas-mcp in HTTP mode).
- OpenRouter is the cloud model gateway; the user brings their own API key.

## Capabilities and Constraints

- Speech-to-text is local only.
- AI changes auto-apply and are undoable per change set (confirmed).
- Data at rest: AES-256-GCM, key in Keychain (this-device-only), iOS Data Protection complete; Face ID / passcode app lock.
- Student privacy (FERPA), confirmed by the user: no student education data reaches an AI, only concealed placeholders. Courses, grades, scores, student IDs, school and people's names are tokenized on device (Rust redactor; LMS JSON scrubbed field by field, building on vishalsachdev/canvas-mcp's anonymization model). Grades are never stored or sent. FERPA governs schools, so the app describes this as a design commitment and never claims certification.
- Undecided: sync/backup across devices (none in v1), Android, iPhone Duo layouts (explicitly deferred by the user).

## Brand Commitments

- Name: "Canvas App" (working name, from the user).
- Look (user, binding): "like an official Apple app, from Apple itself." Standard iOS 26 components, SF Pro, SF Symbols, system colours and materials, Liquid Glass bars. Craft bar: Apple Reminders, Voice Memos, Journal. No custom visual world.

## Evidence on Hand

None. No testimonials, users, or metrics exist; never fabricate them.

## Product Principles

1. Talking is the input; the list is the output. Never make the user type to be understood.
2. Privacy is enforced in code, visible in UI: the user can always see exactly what left the device.
3. Merge, don't duplicate. One obligation, one row, however many times it is said.
4. Every AI change is reversible.
5. Native iOS behavior over invention.

## Accessibility & Inclusion

Dynamic Type, VoiceOver labels on all controls, Reduce Motion honored; voice-first input must have a typed fallback.
