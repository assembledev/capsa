# Capsa

Back up SQLite databases and application files on NixOS without stopping
the service. Capsa takes an online copy of each database, checks it with
`PRAGMA quick_check`, then copies the remaining files. If the export fails,
Restic skips the backup.

## Quick start

Add Capsa to your flake inputs:

```nix
inputs.capsa.url = "github:assembledev/capsa";
```

Include `capsa.nixosModules.default` in your NixOS modules. This example
backs up a service running as `notes` to an initialized Restic repository:

```nix
{
  services.capsa.applications.notes = {
    source = "/var/lib/notes";
    sqlite = [ "notes.db" ];
    exclude = [ "*.log" "cache/" ];
  };

  services.restic.backups.notes = {
    repository = "rest:https://backup.example.org/notes";
    passwordFile = "/run/secrets/restic-password";
    timerConfig = { OnCalendar = "daily"; Persistent = true; };
  };
}
```

Store the Restic repository password in `/run/secrets/restic-password` as
a root-owned file (mode `0600`). Capsa passes it to Restic through systemd
credentials. After applying the configuration, wait for the daily schedule
or run a backup manually:

```sh
sudo systemctl start restic-backups-notes
journalctl -u capsa-export-notes -u restic-backups-notes
```

## Configuration

Each entry under `services.capsa.applications` accepts these options:

| Option | Description |
| --- | --- |
| `source` | Application data directory (required). |
| `user` | Unix account for the export. Defaults to the application name. |
| `jobs` | Restic jobs that back up this application. Use multiple jobs for different destinations or schedules. Defaults to `[ "<application>" ]`. |
| `sqlite` | Top-level database filenames. List each live database explicitly. |
| `exclude` | rsync patterns for files to skip. |
| `secrets` | Runtime credentials to include, e.g. `secrets."signing.key" = "/run/secrets/notes-key";`. |
| `timeout` | Export time limit. Defaults to `"30min"`. |
| `package` | Records the name and version of `services.<application>.package` in `PACKAGE` when available. Override with another Nix package, or set `null` to disable recording. |

Configure schedules, repositories and retention under `services.restic.backups`.
For a local repository, grant `capsa` write access and add the repository
directory to `systemd.services.restic-backups-<job>.serviceConfig.ReadWritePaths`.

## Storage and consistency

The exporter runs as the application user with read-only access to the source
and no network access. Restic runs as `capsa` and reads the export at
`/backup/<application>` instead of the live data.

Each job keeps one plaintext export, including credentials, between runs.
Set `services.capsa.stagingDirectory` to a dedicated directory on private
storage (default: `/var/lib/capsa`, mode `0700`).

Capsa rejects missing or zero-byte SQLite files and compares other files
by checksum before reusing a staged copy. Each database is consistent, but
files and other databases can change between copies.

## Automatic restore checks

Enable a weekly check for each Restic job:

```nix
services.capsa.applications.notes.verify = {
  enable = true;
};
```

Capsa tags each backup with `capsa:<job>`. Checks restore the latest snapshot
matching the host, application path and job tag into a private directory
under `stagingDirectory`. Run each job once before its first check.

Restic verifies file contents. Capsa runs SQLite `integrity_check` and checks
that declared credentials, the package manifest (when configured) and any
extra files listed in `verify.files` are nonempty regular files. Use top-level
filenames for `verify.files`.

Each check temporarily uses enough disk space for a full copy of the
application data. Capsa removes the copy when the check finishes.

Set `verify.calendar` to a systemd calendar expression or `null` for manual
checks only. Scheduled checks have up to one hour of jitter.

```sh
sudo systemctl start capsa-verify-notes
journalctl -u capsa-verify-notes
```

## Restore

With Restic configured for the repository, restore a snapshot to an empty
private directory:

```sh
restic snapshots
restic restore SNAPSHOT_ID --target /private/restore --verify
sqlite3 -readonly /private/restore/backup/notes/notes.db 'PRAGMA integrity_check;'
```

Check the database and attachments. Stop the service before replacing its
data, then restore ownership, permissions and any managed credentials.
