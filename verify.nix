{
  config,
  lib,
  pkgs,
  cfg,
  sandbox,
  packageLabel,
  job,
  tag,
  app,
}:
let
  backup = config.services.restic.backups.${job};
  sender = config.systemd.services."restic-backups-${job}";
  required =
    builtins.attrNames app.secrets
    ++ lib.optional (packageLabel app != "") "PACKAGE"
    ++ app.verify.files;
  local = backup.repository != null && lib.hasPrefix "/" backup.repository;
in
{
  description = "Test the latest Restic restore for ${job}";
  requires = [ "capsa-prepare.service" ];
  wants = [ "network-online.target" ];
  after = [
    "capsa-prepare.service"
    "network-online.target"
  ];
  environment = removeAttrs sender.environment [
    "RESTIC_CACHE_DIR"
    "PATH"
    "TMPDIR"
  ];
  path = [
    backup.package
    pkgs.sqlite
    pkgs.coreutils
    pkgs.nettools
    config.programs.ssh.package
  ];
  serviceConfig =
    sandbox
    // {
      Type = "oneshot";
      User = "capsa";
      UMask = "0077";
      TimeoutStartSec = "12h";
      LoadCredential = sender.serviceConfig.LoadCredential or [ ];
      BindPaths = [ "${cfg.stagingDirectory}/.verify-${job}:/verify" ];
      ReadWritePaths = [ "/verify" ] ++ lib.optional local "${backup.repository}/locks";
      InaccessiblePaths = sender.serviceConfig.InaccessiblePaths;
    }
    // lib.optionalAttrs (backup.environmentFile != null) {
      EnvironmentFile = backup.environmentFile;
    };
  script = ''
    snapshot=/backup/${app.name}
    tag=${lib.escapeShellArg tag}
    options=(${
      lib.escapeShellArgs (
        lib.concatMap (o: [
          "-o"
          o
        ]) backup.extraOptions
      )
    })
    databases=(${lib.escapeShellArgs app.sqlite})
    required=(${lib.escapeShellArgs required})
    ${builtins.readFile ./verify.sh}
  '';
}
