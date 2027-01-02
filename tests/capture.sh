set -euo pipefail
export RESTIC_CACHE_DIR=$PWD/cache HOME=$PWD RESTIC_REPOSITORY=$PWD/repo RESTIC_PASSWORD=test
source=$PWD/live
stage=$PWD/export
CREDENTIALS_DIRECTORY=$PWD/credentials
mkdir "$source" "$stage" "$CREDENTIALS_DIRECTORY"
databases=(app.db)
keys=(key)
excludes=('*.log')
package='example 1'
echo attachment > "$source/file"
echo omit > "$source/debug.log"
echo stale > "$stage/old"
echo secret > "$CREDENTIALS_DIRECTORY/key"
echo wrong > "$source/key"
# Hold a live WAL writer with both committed and uncommitted changes.
coproc WRITER { sqlite3 -batch -bail "$source/app.db"; }
pid=$WRITER_PID
printf '%s\n' 'pragma journal_mode=wal; create table items(id); insert into items values(42); begin; insert into items values(99);' '.print ready' >&"${WRITER[1]}"
read -r -t 10 mode <&"${WRITER[0]}"
read -r -t 10 ready <&"${WRITER[0]}"
test "$mode:$ready" = wal:ready
test -s "$source/app.db-wal"
bash_file=$1
. "$bash_file"
test ! -e "$stage/app.db-wal"
test ! -e "$stage/app.db-shm"
printf '%s\n' 'rollback;' '.quit' >&"${WRITER[1]}"
wait "$pid"
test ! -e "$stage/old"
test ! -e "$stage/debug.log"
restic init
restic backup export
restic restore latest --target "$PWD/out" --verify
saved=$PWD/out/export
test "$(cat "$saved/key")" = secret
test "$(cat "$saved/PACKAGE")" = "$package"
test "$(cat "$saved/file")" = attachment
test "$(sqlite3 "$saved/app.db" 'select id from items')" = 42
# Changes with the same size and timestamp must still replace staged bytes.
echo Attachment > "$source/file"
touch -r "$stage/file" "$source/file"
test "$(stat -c %s "$source/file")" = "$(stat -c %s "$stage/file")"
. "$bash_file"
cmp "$source/file" "$stage/file"
rm "$source/file"
. "$bash_file"
test ! -e "$stage/file"
