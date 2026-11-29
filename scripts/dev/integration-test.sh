#!/usr/bin/env bash
# Runs DockgeClient integration tests against a real Dockge (opt-in).
#
# Reads DECKHAND_IT_* variables from .env.integration at the repo root (git-ignored).
# See .env.integration.example. Read-only by default; set DECKHAND_IT_DESTRUCTIVE=1
# to also run tests that create/modify/delete stacks named deckhand-it-*.
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
envfile="${root}/.env.integration"

if [[ -f "${envfile}" ]]; then
  set -a; source "${envfile}"; set +a
fi
if [[ -z "${DECKHAND_IT_URL:-}" ]]; then
  echo "DECKHAND_IT_URL is not set. Copy .env.integration.example to .env.integration and fill it in." >&2
  exit 1
fi

cd "${root}/DeckhandKit"
exec swift test --filter DockgeIntegrationTests "$@"
