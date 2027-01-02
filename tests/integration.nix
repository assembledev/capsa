{ pkgs, ... }:
{
  name = "capsa";
  requiredFeatures.kvm = false;
  nodes.machine = {
    imports = [
      ../module.nix
      ({ lib, ... }: {
        options.services.demo.package = lib.mkOption {
          type = lib.types.package;
          default = pkgs.sqlite;
        };
      })
    ];
    users.groups.demo = { };
    users.users.demo = {
      isSystemUser = true;
      group = "demo";
    };
    environment.systemPackages = [
      pkgs.restic
      pkgs.sqlite
    ];
    services.capsa.applications.demo = {
      source = "/srv/demo";
      jobs = [
        "demo"
        "second"
      ];
      sqlite = [ "live.db" ];
      verify = {
        enable = true;
        files = [ "file" ];
        calendar = "Sun *-*-* 06:00:00";
      };
      secrets.token = "/run/token";
    };
    services.restic.backups.demo = {
      repository = "/srv/repo";
      passwordFile = "/run/password";
      initialize = true;
      extraBackupArgs = [ "--tag custom" ];
      timerConfig = null;
    };
    services.restic.backups.second = {
      repository = "/srv/repo";
      passwordFile = "/run/password";
      timerConfig = null;
    };
    systemd.services.restic-backups-second.serviceConfig.ReadWritePaths = [ "/srv/repo" ];
    systemd.services.restic-backups-demo = {
      serviceConfig.ReadWritePaths = [ "/srv/repo" ];
      preStart = ''
        test "$(id -un)" = capsa
        test ! -r /run/password
        test -r "$RESTIC_PASSWORD_FILE"
        test ! -r /srv/demo/file
        test -r /backup/demo/live.db
      '';
    };
    systemd.services.capsa-export-demo.preStart = ''
      test "$(id -un)" = demo
      test ! -w /source/file
      test ! -e /sys/class/net/eth0
    '';
  };
  testScript = ''
    machine.start()
    machine.wait_for_unit("multi-user.target")
    machine.succeed("mkdir /srv/demo; install -d -o capsa /srv/repo; echo test >/run/password; echo private >/run/token; chmod 600 /run/password /run/token")
    machine.succeed("echo data >/srv/demo/file; sqlite3 /srv/demo/live.db 'create table items(id); insert into items values(42);'; chown -R demo /srv/demo")
    machine.succeed("systemctl start restic-backups-demo")
    restic = "restic -r /srv/repo -p /run/password "
    machine.succeed(restic + "restore latest --target /restore --verify")
    machine.succeed("grep data /restore/backup/demo/file; grep private /restore/backup/demo/token")
    assert machine.succeed("cat /restore/backup/demo/PACKAGE").strip() == "${pkgs.sqlite.pname} ${pkgs.sqlite.version}"
    assert machine.succeed("sqlite3 /restore/backup/demo/live.db 'select id from items'").strip() == "42"
    machine.succeed("systemctl start capsa-verify-demo")
    machine.succeed("test -d /var/lib/capsa/.verify-demo && test $(ls -A /var/lib/capsa/.verify-demo | wc -l) -eq 0")
    machine.fail("systemctl start capsa-verify-second")
    machine.succeed("truncate -s 0 /srv/demo/live.db")
    machine.fail("systemctl start restic-backups-demo")
    machine.succeed("journalctl -u capsa-export-demo | grep -F 'Expected a nonempty SQLite database: live.db'")
    machine.succeed("echo broken >/srv/demo/live.db")
    machine.fail("systemctl start restic-backups-demo")
    import json
    snapshots = json.loads(machine.succeed(restic + "snapshots --json"))
    assert len(snapshots) == 1
    assert set(snapshots[0]["tags"]) == {"capsa:demo", "custom"}
    machine.succeed("cp /restore/backup/demo/live.db /srv/demo/live.db")
    machine.succeed("systemctl start restic-backups-second")
    machine.succeed("systemctl start capsa-verify-second")
    machine.succeed("mkdir -p /backup; cp -aT /restore/backup/demo /backup/demo; test -s /backup/demo/token && echo broken >/backup/demo/live.db")
    def check_rejected(message: str) -> None:
        machine.succeed("sleep 1; " + restic + "backup --tag capsa:demo /backup/demo && chown -R capsa /srv/repo")
        machine.fail("systemctl start capsa-verify-demo")
        machine.succeed(f"journalctl -u capsa-verify-demo | grep -F '{message}'")
        machine.succeed("test -d /var/lib/capsa/.verify-demo && test $(ls -A /var/lib/capsa/.verify-demo | wc -l) -eq 0")

    check_rejected("SQLite integrity check failed: live.db")
    machine.succeed("cp /restore/backup/demo/live.db /backup/demo/; rm /backup/demo/token")
    check_rejected("Expected a nonempty regular file: token")
    # The latest snapshot for this host and path is bad, but belongs to demo.
    machine.succeed("systemctl start capsa-verify-second")
  '';
}
