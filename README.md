# Capsa

Capsa is a NixOS module for backing up SQLite applications with Restic
without stopping the service. It supports scheduled restore verification,
including database integrity checks.

## Quick start

Add Capsa to your flake inputs:

```nix
inputs.capsa.url = "github:assembledev/capsa/v0.1.0";
```

Add `capsa.nixosModules.default` to your NixOS modules.

This example assumes you already run [Vaultwarden](https://github.com/dani-garcia/vaultwarden/wiki/Backing-up-your-vault)
with SQLite. It backs up the database, attachments, Sends and signing key
daily and checks a restore every week. Set `source` to the directory that
contains `db.sqlite3`.

```nix
{
  services.capsa.applications.vaultwarden = {
    source = "/var/lib/vaultwarden";
    sqlite = [ "db.sqlite3" ];
    exclude = [ "icon_cache/" "tmp/" ];
    verify = {
      enable = true;
      files = [ "rsa_key.pem" ];
    };
  };

  services.restic.backups.vaultwarden = {
    repository = "rest:https://backup.example.org/vaultwarden";
    passwordFile = "/run/secrets/restic-password";
    timerConfig = { OnCalendar = "daily"; Persistent = true; };
  };
}
```

Replace the example URL with an initialized Restic repository. Store its
password in a root-owned file at `/run/secrets/restic-password` (mode `0600`).
Capsa passes the password to Restic through systemd credentials.

After applying the configuration, run the first backup and check it:

```sh
sudo systemctl start restic-backups-vaultwarden
sudo systemctl start capsa-verify-vaultwarden
journalctl -u capsa-export-vaultwarden -u restic-backups-vaultwarden -u capsa-verify-vaultwarden
```

## Configuration

Set these options under `services.capsa.applications.<name>`:

| Option | Description |
| --- | --- |
| `source` | Directory to back up. Required. |
| `user` | Static Unix account that reads the source. Defaults to the application name. |
| `jobs` | Restic job names. Defaults to `[ "<name>" ]`. Use multiple jobs for different destinations or schedules. |
| `sqlite` | SQLite filenames directly under `source`. List each live database explicitly. |
| `exclude` | rsync patterns for files to skip. |
| `secrets` | Credentials to include in the backup, e.g. `secrets."signing.key" = "/run/secrets/signing-key";`. |
| `timeout` | Time limit for the local export. Defaults to `"30min"`. |
| `package` | Package whose name and version go into `PACKAGE`. Defaults to `services.<name>.package` when available. Set to `null` to omit it. |
| `verify.enable` | Enable restore checks for each job. Off by default. |
| `verify.calendar` | systemd calendar expression. Defaults to `"weekly"`. Set to `null` for manual checks only. |
| `verify.files` | Additional top-level files that must be present and nonempty after a restore. |

Configure repositories, schedules and retention under `services.restic.backups`.
For a local repository, grant the `capsa` user write access and add the directory
to `systemd.services.restic-backups-<job>.serviceConfig.ReadWritePaths`.

## How backups work

The exporter runs as the application user with read-only access to the source
and no network access. It takes an online copy of each SQLite database and
runs `PRAGMA quick_check` before copying the remaining files with rsync.
It compares files by checksum so changes are picked up even when the size
and modification time stay the same.

Each database copy is consistent on its own. Attachments and other databases
can change between copies. A missing or empty database fails the export.
Restic only runs after a successful export.

Restic runs as `capsa` and reads the export at `/backup/<name>`. Each job keeps
one plaintext copy, including any credentials listed in `secrets`. Use a
dedicated directory on private storage for `services.capsa.stagingDirectory`
(default: `/var/lib/capsa`, mode `0700`).

## Restore checks

Capsa restores the latest snapshot matching the host, application path and
`capsa:<job>` tag. Run each job once before its first check. Scheduled checks
start up to an hour after the configured time.

Restic verifies the restored files. Capsa runs SQLite `integrity_check` and
checks that the configured credentials, package manifest and any files in
`verify.files` are nonempty regular files.

Each check needs enough free space in `stagingDirectory` for a full restore.
Capsa removes the temporary copy when the check finishes.

## Restore an application

With Restic configured for the repository, choose a snapshot and restore it
to an empty private directory:

```sh
restic snapshots --tag capsa:vaultwarden
restic restore SNAPSHOT_ID --target /private/restore --verify
sqlite3 -readonly /private/restore/backup/vaultwarden/db.sqlite3 'PRAGMA integrity_check;'
```

Check the output for `ok` and inspect the restored files. Stop the service
before replacing its data. Restore ownership, permissions and any managed
credentials before restarting it.

## License

[MIT](LICENSE)
