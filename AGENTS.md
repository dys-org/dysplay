# AGENTS.md

Non-obvious rules for this repo (see `PRODUCT.md` and `research/README.md` for scope and locked v1 decisions):

- At the start of a new session, read `HANDOFF.md` if present.
- Keep all tracked docs shareable; private/machine-specific notes belong in git-ignored `NOTES.md` or `HANDOFF.md`.
- Target **macOS 26+ on Apple Silicon only**; do not add Intel or legacy `SFSpeechRecognizer` fallbacks unless explicitly requested.
- Recording invariants: keep frame reordering disabled (`AVVideoAllowFrameReorderingKey = false`, no B-frames), tag HEVC as `hvc1` (never `hev1`), use 1–2 s keyframes, and mix output audio into a single 48 kHz AAC track.
- File safety: never mutate or delete an original recording before an edited export finishes and validates; stage temporary files on the same volume outside synced folders (e.g. Dropbox) and swap via `FileManager.replaceItemAt`.
- Licensing: do not copy code from AGPL/GPL repos (`Cap` non-MIT crates, `QuickRecorder`, `LosslessCut`, `OBS`) or unlicensed repos (`Azayaka`, `anomalyco/clip`, `pitchcam`); preserve copyright notices when adapting MIT code.

## Change loop

For non-trivial code changes, before finishing:

1. The author runs the `streamline` skill.
2. A different model reviews the diff and intent, not the author's conclusions:
   - Executor code: you review it.
   - Your own code: headless `pi -p --thinking medium` multi-angle review with another vendor's model (e.g. `openai/gpt-6.3-astra`).
   - Milestones or high-risk changes (file safety/atomic swap, permissions, capture sync/encoding invariants): use `--thinking high`, and at milestones both models follow the `multi-angle-code-review` skill.
3. Verify and fix only real bugs and security issues; commit and release when asked.
