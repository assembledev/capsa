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
      sqlite = [ "live.db" ];
      secrets.token = "/run/token";
    };
    services.restic.backups.demo = {
      repository = "/srv/repo";
      passwordFile = "/run/password";
      initialize = true;
      timerConfig = null;
    };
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
    machine.succeed("echo broken >/srv/demo/live.db")
    machine.fail("systemctl start restic-backups-demo")
    import json
    assert len(json.loads(machine.succeed(restic + "snapshots --json"))) == 1
  '';
}
