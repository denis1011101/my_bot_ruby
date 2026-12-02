#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."

fail() {
  printf 'secrets sync: %s\n' "$*" >&2
  exit 1
}

mkdir -p tmp
exec {sync_lock}>>tmp/family_backup.lock
flock "$sync_lock"
export GIT_TERMINAL_PROMPT=0

if [[ -f .env ]]; then
  set -a
  source .env
  set +a
fi

repo="$PWD/data/secrets"
[[ $(git -C "$repo" rev-parse --show-toplevel) == "$repo" ]] || fail 'private submodule is not initialized'
branch=$(git config -f .gitmodules --get submodule.data/secrets.branch)
tracking="refs/remotes/origin/$branch"
destination="refs/heads/$branch"
temp=''
scratch=''

cleanup() {
  if [[ -n "$scratch" && -e "$scratch/.git" ]]; then
    git -C "$repo" worktree remove --force "$scratch" >/dev/null 2>&1 || true
  fi
  if [[ -n "$temp" ]]; then rm -rf -- "$temp"; fi
}
trap cleanup EXIT

require_clean() {
  local status
  status=$(git -C "$repo" status --porcelain) || fail 'could not check private submodule'
  [[ -z "$status" ]] || fail 'private submodule has local changes; keeping them'
}

fetch_upstream() {
  # Git may include its credential-bearing remote URL in errors.
  timeout 45 git -C "$repo" fetch --quiet --no-tags origin "$destination:$tracking" >/dev/null 2>&1 ||
    fail 'could not fetch the configured private branch'
  git -C "$repo" rev-parse --verify "$tracking^{commit}"
}

update_checkout() {
  local target=$1 current
  require_clean
  current=$(git -C "$repo" rev-parse HEAD)
  [[ "$current" != "$target" ]] || return 0
  git -C "$repo" merge-base --is-ancestor "$current" "$target" ||
    fail 'private branch moved or local commits are pending; keeping the checkout'
  git -C "$repo" checkout --quiet --detach --no-overwrite-ignore "$target"
}

require_clean
upstream=$(fetch_upstream)
update_checkout "$upstream"
if [[ ${FAMILY_SYNC_PUSH:-} != 1 || -z ${FAMILY_CHAT_ID:-} ]]; then
  printf '[%s] private data synced\n' "$(date)"
  exit 0
fi

temp=$(mktemp -d)
scratch="$temp/checkout"
for attempt in 1 2 3; do
  git -C "$repo" worktree add --quiet --detach "$scratch" "$upstream" || fail 'could not prepare a clean snapshot checkout'
  BUNDLE_WITHOUT=${BUNDLE_WITHOUT:-development:test} bin/systemd_exec ruby bin/family_data export-common "$scratch/common_list.yml"
  if git -C "$scratch" diff --quiet -- common_list.yml; then
    printf '[%s] private data synced; family snapshot is current\n' "$(date)"
    exit 0
  fi

  git -C "$scratch" add -- common_list.yml
  git -C "$scratch" -c user.name=my_bot_ruby -c user.email=my_bot_ruby@localhost \
    commit --quiet -m 'Back up family data in common_list.yml' -- common_list.yml
  commit=$(git -C "$scratch" rev-parse HEAD)
  if timeout 45 git -C "$scratch" push --quiet origin "HEAD:$destination" >/dev/null 2>&1; then
    update_checkout "$commit"
    printf '[%s] private data synced; family snapshot pushed as %.12s\n' "$(date)" "$commit"
    exit 0
  fi

  git -C "$repo" worktree remove --force "$scratch"
  latest=$(fetch_upstream)
  [[ "$latest" != "$upstream" ]] || fail 'could not push the family snapshot to the private branch'
  upstream=$latest
  update_checkout "$upstream"
done
fail 'private branch kept changing during family export; try again on the next sync'
