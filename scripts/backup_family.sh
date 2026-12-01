#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."

mkdir -p tmp
exec {backup_lock}>>tmp/family_backup.lock
flock "$backup_lock"

if [ -f .env ]; then
  set -a
  source .env
  set +a
fi

: "${FAMILY_BACKUP_REPO:?Set FAMILY_BACKUP_REPO to a dedicated checkout of the private backup repository}"
backup_repo=$(git -C "$FAMILY_BACKUP_REPO" rev-parse --show-toplevel)
if [[ "$backup_repo" == "$PWD" || "$backup_repo" == "$PWD/data/secrets" ]]; then
  echo 'Use a dedicated checkout for family backups.' >&2
  exit 1
fi

bundle exec ruby bin/family_data export "$backup_repo/family.yml"
git -C "$backup_repo" add -- family.yml
if ! git -C "$backup_repo" diff --cached --quiet -- family.yml; then
  git -C "$backup_repo" commit -m 'Back up family data' -- family.yml
fi
git -C "$backup_repo" push
