# The service mounts a private per-job workspace at /verify.
set -euo pipefail
umask 0077
target=$(mktemp -d /verify/restore.XXXXXXXX)
trap 'rm -rf -- "$target"' EXIT

restic "${options[@]}" --no-cache restore latest --host "$(hostname)" \
  --tag "$tag" --path "$snapshot" --include "$snapshot" --target "$target" --verify

data=$target$snapshot
test -d "$data" && test ! -L "$data" && test ! -L "$target/backup" || exit 1
for file in "${required[@]}" "${databases[@]}"; do
  if [[ ! -f "$data/$file" || -L "$data/$file" || ! -s "$data/$file" ]]; then
    echo "Expected a nonempty regular file: $file" >&2
    exit 1
  fi
done
for db in "${databases[@]}"; do
  for suffix in -wal -shm -journal; do
    if [[ -e "$data/$db$suffix" || -L "$data/$db$suffix" ]]; then
      echo "Unexpected SQLite sidecar for $db" >&2
      exit 1
    fi
  done
  if [[ $(sqlite3 -batch -bail -readonly "$data/$db" 'PRAGMA integrity_check;') != ok ]]; then
    echo "SQLite integrity check failed: $db" >&2
    exit 1
  fi
done
echo "Verified $snapshot"
