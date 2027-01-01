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

Each SQLite copy is consistent. Files and other databases can change between
copies.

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

## Tests

Run `nix flake check` on x86_64-linux for the Restic round trip and NixOS VM test.
