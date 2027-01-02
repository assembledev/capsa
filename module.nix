{
  config,
  options,
  lib,
  pkgs,
  ...
}:
let
  inherit (lib) mkOption types;
  cfg = config.services.capsa;
  packageLabel =
    app:
    if app.package == null || (app.package.version or "") == "" then
      ""
    else
      "${app.package.pname or app.name} ${app.package.version}";
  label = types.strMatching "[a-zA-Z0-9][a-zA-Z0-9_.-]*";
  absolute = types.strMatching "(/[a-zA-Z0-9_][a-zA-Z0-9_.-]*)+";
  applications = builtins.attrValues cfg.applications;
  jobs = lib.concatMap (app: map (job: { inherit app job; }) app.jobs) applications;
  checks = builtins.filter (x: x.app.verify.enable) jobs;
  names = map (x: x.job) jobs;
  jobTag = job: "capsa:${job}";
  stage = job: "${cfg.stagingDirectory}/${job}";
  overlaps = a: b: lib.hasPrefix "${a}/" "${b}/" || lib.hasPrefix "${b}/" "${a}/";
  directories = pkgs.writeText "capsa.conf" (
    lib.concatLines (
      [ "d ${cfg.stagingDirectory} 0700 root root -" ]
      ++ map ({ app, job }: "d ${stage job} 0750 ${app.user} capsa -") jobs
      ++ map ({ job, ... }: "d ${cfg.stagingDirectory}/.verify-${job} 0700 capsa capsa -") checks
    )
  );
  sandbox = {
    NoNewPrivileges = true;
    ProtectSystem = "strict";
    ProtectHome = true;
    PrivateDevices = true;
    PrivateTmp = true;
    ProtectKernelTunables = true;
    ProtectKernelModules = true;
    ProtectControlGroups = true;
    RestrictSUIDSGID = true;
    CapabilityBoundingSet = [ "" ];
    LimitCORE = 0;
  };
  servicesFor =
    { app, job }:
    let
      export = "capsa-export-${job}";
      path = "/backup/${app.name}";
      passwordFile = config.services.restic.backups.${job}.passwordFile;
      loadPassword = passwordFile != null && lib.hasPrefix "/" passwordFile;
    in
    {
      ${export} = {
        description = "Capture ${app.name} for Restic job ${job}";
        requires = [ "capsa-prepare.service" ];
        after = [ "capsa-prepare.service" ];
        unitConfig = {
          RequiresMountsFor = app.source;
          RefuseManualStart = true;
        };
        path = [
          pkgs.sqlite
          pkgs.rsync
          pkgs.coreutils
        ];
        serviceConfig = sandbox // {
          Type = "oneshot";
          User = app.user;
          Group = "capsa";
          PrivateNetwork = true;
          TimeoutStartSec = app.timeout;
          BindReadOnlyPaths = [ "${app.source}:/source" ];
          BindPaths = [ "${stage job}:/export" ];
          ReadWritePaths = [ "/export" ];
          LoadCredential = lib.mapAttrsToList (key: file: "${key}:${file}") app.secrets;
        };
        script = ''
          source=/source
          stage=/export
          databases=(${lib.escapeShellArgs app.sqlite})
          keys=(${lib.escapeShellArgs (builtins.attrNames app.secrets)})
          excludes=(${lib.escapeShellArgs app.exclude})
          package=${lib.escapeShellArg (packageLabel app)}
          ${builtins.readFile ./capture.sh}
        '';
      };
      "restic-backups-${job}" = {
        requires = [ "${export}.service" ];
        after = [ "${export}.service" ];
        environment.RESTIC_PASSWORD_FILE = lib.mkIf loadPassword (lib.mkForce "%d/capsa-password");
        serviceConfig = sandbox // {
          UMask = "0077";
          LoadCredential = lib.mkIf loadPassword [ "capsa-password:${passwordFile}" ];
          BindReadOnlyPaths = [ "${stage job}:${path}" ];
          InaccessiblePaths = lib.unique (map (a: "-${a.source}") applications);
        };
      };
    };
in
{
  options.services.capsa = {
    stagingDirectory = mkOption {
      type = absolute;
      default = "/var/lib/capsa";
      description = "Dedicated root-only directory for reusable plaintext exports.";
    };
    applications = mkOption {
      default = { };
      description = "Application captures, each feeding one or more dedicated Restic jobs.";
      type = types.attrsOf (
        types.submodule (
          { name, ... }: {
            options = {
              name = mkOption {
                type = label;
                readOnly = true;
                default = name;
              };
              user = mkOption {
                type = label;
                default = name;
                description = "Static non-root application account.";
              };
              source = mkOption {
                type = absolute;
                description = "Application state directory.";
              };
              jobs = mkOption {
                type = types.nonEmptyListOf label;
                default = [ name ];
                description = "Names under services.restic.backups.";
              };
              sqlite = mkOption {
                type = types.listOf label;
                default = [ ];
                description = "Top-level SQLite filenames.";
              };
              secrets = mkOption {
                type = types.attrsOf absolute;
                default = { };
                description = "Export filename to runtime credential path.";
              };
              exclude = mkOption {
                type = types.listOf types.str;
                default = [ ];
                description = "Rsync exclude patterns.";
              };
              verify = {
                enable = lib.mkEnableOption "restore checks for each Restic job";
                calendar = mkOption {
                  type = types.nullOr types.str;
                  default = "weekly";
                  description = "Systemd calendar schedule, or null for manual checks only.";
                };
                files = mkOption {
                  type = types.listOf label;
                  default = [ ];
                  description = "Additional nonempty top-level files required in the restored snapshot.";
                };
              };
              timeout = mkOption {
                type = types.str;
                default = "30min";
                description = "Systemd capture timeout.";
              };
              package = mkOption {
                type = types.nullOr types.package;
                default =
                  if options.services.${name}.package.isDefined or false then
                    config.services.${name}.package
                  else
                    null;
                defaultText = lib.literalExpression "config.services.<name>.package or null";
                description = "Package whose name and version are saved in PACKAGE. Set to null to disable.";
              };
            };
          }
        )
      );
    };
  };

  config = lib.mkIf (applications != [ ]) {
    assertions = [
      {
        assertion = lib.length names == lib.length (lib.unique names);
        message = "Each Capsa Restic job must have exactly one application.";
      }
      {
        assertion = !overlaps "/backup" cfg.stagingDirectory;
        message = "Capsa reserves /backup for Restic bind mounts.";
      }
    ]
    ++ lib.concatMap (
      app:
      let
        keys = builtins.attrNames app.secrets;
        reserved =
          keys
          ++ lib.optional (packageLabel app != "") "PACKAGE"
          ++ lib.concatMap (
            db:
            map (s: db + s) [
              ""
              "-wal"
              "-shm"
              "-journal"
            ]
          ) app.sqlite;
      in
      [
        {
          assertion =
            !(builtins.elem app.user [
              "root"
              "capsa"
            ])
            && builtins.match "[0-9]+" app.user == null;
          message = "Capsa requires a distinct non-root account for ${app.name}.";
        }
        {
          assertion = lib.all label.check keys && lib.length reserved == lib.length (lib.unique reserved);
          message = "Invalid or conflicting Capsa export filenames for ${app.name}.";
        }
        {
          assertion = !overlaps app.source cfg.stagingDirectory && !overlaps app.source "/backup";
          message = "Capsa source ${app.source} overlaps staging or /backup.";
        }
      ]
    ) applications;

    users.groups.capsa = { };
    users.users.capsa = {
      isSystemUser = true;
      group = "capsa";
    };
    services.restic.backups = lib.listToAttrs (
      map (
        { app, job }:
        lib.nameValuePair job {
          user = "capsa";
          paths = [ "/backup/${app.name}" ];
          extraBackupArgs = [ "--tag ${jobTag job}" ];
          createWrapper = false;
        }
      ) jobs
    );
    systemd.timers = lib.listToAttrs (
      map (
        { app, job }:
        lib.nameValuePair "capsa-verify-${job}" {
          wantedBy = [ "timers.target" ];
          timerConfig = {
            OnCalendar = app.verify.calendar;
            Persistent = true;
            RandomizedDelaySec = "1h";
          };
        }
      ) (builtins.filter (x: x.app.verify.calendar != null) checks)
    );
    systemd.services = lib.mkMerge (
      [
        {
          capsa-prepare = {
            description = "Prepare private Capsa staging directories";
            # Each backup and verification starts this shared oneshot, even on success.
            startLimitIntervalSec = 0;
            unitConfig.RequiresMountsFor = cfg.stagingDirectory;
            serviceConfig = {
              Type = "oneshot";
              ExecStart = "${config.systemd.package}/bin/systemd-tmpfiles --create ${directories}";
            };
          };
        }
      ]
      ++ map servicesFor jobs
      ++ map ({ app, job }: {
        "capsa-verify-${job}" = import ./verify.nix {
          tag = jobTag job;
          inherit
            config
            lib
            pkgs
            cfg
            sandbox
            packageLabel
            app
            job
            ;
        };
      }) checks
    );
  };
}
