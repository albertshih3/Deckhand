# Contributing to Deckhand

## Branches

| Branch    | Purpose                    | Protection |
|-----------|----------------------------|------------|
| `main`    | Released / shippable code  | PR only, merge commit only, all CI required (incl. UI tests), branch must be up to date, conversations resolved, **no bypass** |
| `staging` | Pre-release verification   | PR only (from `develop`), merge commit only, all CI required; admin may bypass |
| `develop` | Integration — loosest      | Direct pushes OK; no force-push or deletion |

All three branches block deletion and force-pushes. `v*` tags cannot be moved or deleted.

## Flow

```
feature/* ──PR (squash)──▶ develop ──PR (merge)──▶ staging ──PR (merge)──▶ main
                                └────────PR (merge), staging skipped──────────▶ main
hotfix/* (from main) ──PR (merge)──▶ main
```

- Work on `feature/*`, `fix/*`, `chore/*` branches off `develop`, or commit straight to `develop` for small things.
- **Squash** PRs into `develop`. **Merge commit** (never squash) for promotions into `staging` / `main` — squashing promotions breaks shared history.
- `develop → main` directly is allowed; `staging` is kept in sync automatically.
- PRs into `staging` must come from `develop`; PRs into `main` must come from `develop`, `staging`, or `hotfix/*` (enforced by the `source-branch` check).

### Automatic sync

On every push to `main`, the **Sync branches** workflow fast-forwards `staging` and `develop` to `main`.
If `develop` has diverged it merges `main` into it; if that conflicts (or `staging` diverged) it opens a `main → <branch>` PR — merge it with a merge commit.

## PR titles

PRs into `develop` are squashed, so the **PR title becomes the commit message** and must follow [Conventional Commits](https://www.conventionalcommits.org):

```
type(scope)?: summary
```

Types: `feat`, `fix`, `chore`, `refactor`, `test`, `docs`, `ci`, `perf`, `build`. Example: `fix(kit): reconnect socket on wake`.
Promotion PRs are exempt — title them `Release: develop → main`.

## CI

| Check | Runs on | Required for |
|---|---|---|
| `kit-tests` | every PR | staging, main |
| `dockge-integration` (`DockgeClient` on Linux vs. a real Dockge container) | every PR | staging, main |
| `ios` (build + `DeckhandTests`) | every PR | staging, main |
| `macos` (build) | every PR | staging, main |
| `watchos` (build) | every PR | staging, main |
| `ui-tests` (`DeckhandUITests`) | PRs into staging / main | staging, main |
| `source-branch` | every PR | staging, main |
| `pr-title` | PRs into develop | advisory |

> **Xcode 27 note:** GitHub's standard macOS runners don't ship Xcode 27 yet, which this project requires. Until they do, `ios`, `macos`, `watchos` and `ui-tests` skip with a warning (and report success); they start enforcing automatically once the runner image has Xcode 27. `kit-tests` runs for real today.

CI also runs on pushes to `develop` (advisory) and can be triggered manually (Actions → CI → Run workflow).

## Releases

Manual for now. When a build from `main` goes to TestFlight / the App Store:

1. Bump `MARKETING_VERSION` in Xcode (via a PR).
2. Tag the commit on `main`: `git tag v0.3.0 && git push origin v0.3.0`.

Tags are immutable once pushed.

## Dependencies

Dependabot opens weekly PRs into `develop` for Swift packages and GitHub Actions.

## Running on your iPhone

1. Turn on **Developer Mode** on the iPhone (Settings → Privacy & Security → Developer Mode).
2. Open `Deckhand.xcodeproj`, select the **Deckhand** and **Deckhand Watch App** targets → Signing & Capabilities → choose your **Team** with *Automatically manage signing*.
3. Pick your iPhone as the run destination and press ⌘R.

**Capabilities (`DECKHAND_CAPABILITIES`).** By default the app builds **without** iCloud, Push and Access Wi-Fi Information so any team works, including a free Personal Team. iCloud sync and Wi-Fi-name rules are then hidden; automatic home/remote switching falls back to checking whether the home address answers. Background updates and notifications need no special capability.

With a paid developer account, enable them:
1. In the Apple Developer portal (or Xcode's **+ Capability**), add **iCloud** (CloudKit, container `iCloud.net.hackfoundry.Deckhand`), **Push Notifications** and **Access Wi-Fi Information** to the `net.hackfoundry.Deckhand` App ID.
2. Set the **Deckhand** target's `DECKHAND_CAPABILITIES` build setting to `YES`. This switches to `Config/Deckhand-iOS.entitlements` and tells the app at runtime.

**Demo mode:** add the launch argument `-DeckhandMock` (Edit Scheme → Run → Arguments).

**Background updates.** A run of in-flight actions uses one `BGContinuedProcessingTask` (which iOS always shows as its own system card; there is no API to hide it) and one rich Live Activity provided by the embedded `DeckhandWidgets` extension. `BGContinuedProcessingTask` only runs on a real device; the simulator has no `BGTaskScheduler` and reports "BGTaskScheduler is not available on this platform". The Live Activity itself (Lock Screen, Dynamic Island and Watch Smart Stack) can be previewed and tested in the simulator, and `NSSupportsLiveActivities` is already set in `Config/Deckhand-Info.plist`. Live Activities turned off or unavailable leave the rest of the app working normally.
