#!/usr/bin/env bash
#
# Sync this fork with its GitHub upstream.
#
# This repo is a fork of github.com/deepseek-ai/dsh-superagent-prototype. The upstream's
# .github/workflows only run on GitHub, so nothing here pulls upstream changes
# back in; this script is what the CNB pipelines (.cnb.yml) run on a schedule
# and on demand.
#
# It is deliberately a standalone script rather than an inline pipeline stage:
# the logic is worth testing, and you can run it locally:
#
#   UPSTREAM_REPO=https://github.com/deepseek-ai/dsh-superagent-prototype.git \
#     DRY_RUN=1 ./scripts/sync-upstream.sh
#
# Exit codes:
#   0  up to date, or synced successfully
#   2  usage / environment error
#   3  merge conflict, rolled back to a clean tree
#   1  anything else (network, push rejected, ...)
#
# Environment:
#   UPSTREAM_REPO   upstream clone URL (default: the GitHub repo)
#   UPSTREAM_BRANCH upstream branch to follow (default: main)
#   TARGET_BRANCH   local branch to update (default: the checked-out branch)
#   SYNC_STRATEGY   merge (default) | rebase
#   DRY_RUN         1 = fetch and report, change nothing
#   GITHUB_TOKEN    optional; injected into the fetch URL for API rate limits
#                   and for when the upstream turns private. Never written to
#                   .git/config.
#   CNB_TOKEN       used by the pipeline to push back to this repo. Absent
#                   locally, in which case the existing credentials are used.
set -euo pipefail

UPSTREAM_REPO="${UPSTREAM_REPO:-https://github.com/deepseek-ai/dsh-superagent-prototype.git}"
UPSTREAM_BRANCH="${UPSTREAM_BRANCH:-main}"
SYNC_STRATEGY="${SYNC_STRATEGY:-merge}"
DRY_RUN="${DRY_RUN:-0}"

die() { echo "ERROR: $*" >&2; exit 2; }

case "$SYNC_STRATEGY" in
  merge|rebase) ;;
  *) die "SYNC_STRATEGY must be 'merge' or 'rebase', got '$SYNC_STRATEGY'." ;;
esac

git rev-parse --git-dir >/dev/null 2>&1 || die "not inside a git repository."

TARGET_BRANCH="${TARGET_BRANCH:-$(git symbolic-ref --quiet --short HEAD || true)}"
[ -n "$TARGET_BRANCH" ] || die "TARGET_BRANCH unset and HEAD is detached."

# A token, when given, lives only in this fetch URL; no remote is added or
# rewritten, so nothing secret reaches .git/config.
FETCH_URL="$UPSTREAM_REPO"
if [ -n "${GITHUB_TOKEN:-}" ]; then
  case "$UPSTREAM_REPO" in
    https://github.com/*)
      FETCH_URL="https://x-access-token:${GITHUB_TOKEN}@github.com/${UPSTREAM_REPO#https://github.com/}"
      ;;
  esac
fi

# Fetch into a scratch ref; no remote is added or rewritten.
git fetch --no-tags "$FETCH_URL" "refs/heads/${UPSTREAM_BRANCH}:refs/remotes/upstream/${UPSTREAM_BRANCH}"

UPSTREAM_TIP="upstream/${UPSTREAM_BRANCH}"

# Already contained in HEAD? Then this run is a no-op.
if git merge-base --is-ancestor "$UPSTREAM_TIP" HEAD; then
  echo "Already up to date with ${UPSTREAM_REPO} ${UPSTREAM_BRANCH} ($(git rev-parse --short "$UPSTREAM_TIP"))."
  exit 0
fi

BEHIND=$(git rev-list --count "HEAD..${UPSTREAM_TIP}")
AHEAD=$(git rev-list --count "${UPSTREAM_TIP}..HEAD")
echo "Upstream is ${BEHIND} commit(s) ahead; ${TARGET_BRANCH} has ${AHEAD} local commit(s)."

if [ "$DRY_RUN" = "1" ]; then
  echo "DRY_RUN=1: would ${SYNC_STRATEGY} ${UPSTREAM_TIP} into ${TARGET_BRANCH}, then push. Nothing changed."
  exit 0
fi

if [ "$SYNC_STRATEGY" = "rebase" ]; then
  git rebase "$UPSTREAM_TIP" || {
    git rebase --abort || true
    echo "ERROR: rebase conflicted and was aborted; ${TARGET_BRANCH} is unchanged." >&2
    exit 3
  }
else
  git merge --no-edit "$UPSTREAM_TIP" || {
    # Roll back, so a half-finished merge never reaches the next run.
    git merge --abort || true
    echo "ERROR: merge conflicted and was aborted; ${TARGET_BRANCH} is unchanged." >&2
    echo "Resolve it by hand: git merge ${UPSTREAM_TIP}, or re-run with SYNC_STRATEGY=rebase." >&2
    exit 3
  }
fi

# Push back to this repo. Pass CNB_TOKEN on the command line so it stays out
# of .git/config; locally it is unset and origin's own credentials are used.
if [ -n "${CNB_TOKEN:-}" ]; then
  git -c http.extraheader="Authorization: Basic $(printf 'cnb:%s' "$CNB_TOKEN" | base64 | tr -d '\n')" \
    push origin "HEAD:refs/heads/${TARGET_BRANCH}"
else
  git push origin "HEAD:refs/heads/${TARGET_BRANCH}"
fi
echo "Synced ${TARGET_BRANCH} to $(git rev-parse --short HEAD)."
