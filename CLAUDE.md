# Deckhand

iOS / macOS / watchOS app (Xcode project `Deckhand.xcodeproj`) plus the local Swift package `DeckhandKit`.

## Git workflow

Follow [CONTRIBUTING.md](CONTRIBUTING.md). Key rules for agents:

- Never push to `main` or `staging` directly — they are PR-only. Start work from `develop`.
- PR titles into `develop` must be Conventional Commits (`feat(scope): …`); they become the squash commit message.
- Promotion PRs (`develop → staging/main`, `staging → main`) use **merge commits**, never squash.
- Don't hand-sync `staging`/`develop` after merging to `main`; the Sync branches workflow does it.
