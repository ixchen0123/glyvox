# Production repairs

The findings of the September 2026 production audit are fixed. The rules they
established are part of the current contracts:

| Area | Contract |
|---|---|
| Recording prerequisites, session ownership, kept audio and retry | Recording and recovery invariants in [`CLAUDE.md`](../CLAUDE.md) |
| Insertion targets, read-back and recovery notices | [accessibility.md](accessibility.md#insertion-warnings-with-permission-granted) |
| Incomplete responses, deadlines and raw-transcript fallback | [refinement-providers.md](refinement-providers.md) and the Rules in [`CLAUDE.md`](../CLAUDE.md) |
| Credentials that never prompt | [keychain-access.md](keychain-access.md) |
| Model installation and downloads | [local-speech-models.md](local-speech-models.md) |
| Signing, notarization and the prompt gate | [updates.md](updates.md#production-readiness-gates) |
