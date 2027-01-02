# Sourced by the exporter. All filenames for databases and credentials are
# validated by the module. The destination is private to this job.
set -euo pipefail
umask 0027
filters=()
for db in "${databases[@]}"; do
  # SQLite accepts a zero-byte file as a new database.
  if [[ ! -f "$source/$db" || -L "$source/$db" || ! -s "$source/$db" ]]; then
    echo "Expected a nonempty SQLite database: $db" >&2
    exit 1
  fi
  rm -f -- "$stage/$db"{,-wal,-shm,-journal}
  (
    cd "$stage"
    # Pin the read transaction so a busy WAL cannot keep restarting .backup.
    sqlite3 -bail -readonly "$source/$db" \
      'BEGIN; SELECT 1 FROM sqlite_schema LIMIT 1;' \
      ".backup $db" 'ROLLBACK;' >/dev/null
    test "$(sqlite3 -bail -readonly "$db" 'PRAGMA quick_check;')" = ok
  )
  filters+=("--filter=P /$db" "--exclude=/$db")
  for suffix in -wal -shm -journal; do
    filters+=("--exclude=/$db$suffix")
  done
done
for key in "${keys[@]}"; do filters+=("--exclude=/$key"); done
for pattern in "${excludes[@]}"; do filters+=("--exclude=$pattern"); done
if [[ -n "$package" ]]; then filters+=("--exclude=/PACKAGE"); fi

# A vanished file during a live walk is not a transfer failure. Other
# errors must prevent Restic from seeing a partial export.
rsync -rlt --checksum --perms --chmod=D750,F640 --delete-excluded \
  "${filters[@]}" -- "$source/" "$stage/" || {
    status=$?
    if [[ $status != 24 ]]; then exit "$status"; fi
    echo "Files vanished during live capture" >&2
  }
for key in "${keys[@]}"; do
  install -m 0640 "$CREDENTIALS_DIRECTORY/$key" "$stage/$key"
done
if [[ -n "$package" ]]; then printf '%s\n' "$package" > "$stage/PACKAGE"; fi
