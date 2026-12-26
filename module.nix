{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.services.windows-vm;

  inherit (lib)
    concatStringsSep
    literalExpression
    mkDefault
    mkEnableOption
    mkIf
    mkOption
    optional
    optionalString
    types
    ;

  containerName = "windows-vm";
  serviceName = "docker-windows-vm";
  unitName = "${serviceName}.service";
  readyFile = "/run/windows-vm/ready";
  passwordEnvFile = "/run/windows-vm/password.env";

  vmPackage = pkgs.callPackage ./package.nix {
    inherit (cfg)
      username
      storageDir
      sharedDir
      webPort
      rdpPort
      rdpScale
      rdpExtraArgs
      desktopEntry
      ;
    remoteAppClient = cfg.remoteApp.client;
    remoteAppExtraArgs = cfg.remoteApp.extraArgs;
    serviceName = unitName;
    passwordFile = if cfg.passwordFile == null then null else toString cfg.passwordFile;
    readyFile = readyFile;
  };

  remoteAppOemInstallBat = pkgs.writeText "windows-vm-remoteapp-install.bat" (
    lib.replaceStrings [ "\n" ] [ "\r\n" ] ''
      @echo off
      reg add "HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Terminal Server\TSAppAllowList" /v fDisabledAllowList /t REG_DWORD /d 1 /f
      reg add "HKLM\SOFTWARE\Policies\Microsoft\Windows NT\Terminal Services" /v fAllowUnlistedRemotePrograms /t REG_DWORD /d 1 /f
    ''
  );

  remoteAppOemDir = pkgs.runCommand "windows-vm-oem" { } ''
    install -d "$out"
    install -m 0644 ${remoteAppOemInstallBat} "$out/install.bat"
  '';

  mkRemoteApp =
    id: app:
    let
      wmClass = if app.wmClass != null then app.wmClass else "windows-vm-${id}";
      launcher = pkgs.writeShellApplication {
        name = "windows-vm-app-${id}";
        text = ''
          exec ${cfg.package}/bin/windows-vm app --name ${lib.escapeShellArg app.name} --wm-class ${lib.escapeShellArg wmClass} ${lib.escapeShellArg app.program} ${lib.escapeShellArgs app.args}
        '';
      };
      desktopFile = pkgs.writeText "windows-vm-${id}.desktop" ''
        [Desktop Entry]
        Type=Application
        Version=1.0
        Name=${app.name}
        Exec=${launcher}/bin/windows-vm-app-${id}
        Icon=${if app.icon == null then "windows-vm" else app.icon}
        Terminal=${if app.terminal then "true" else "false"}
        Categories=${
          concatStringsSep ";" (if app.categories == [ ] then [ "Utility" ] else app.categories)
        };
        StartupWMClass=${wmClass}
        StartupNotify=true
      '';
    in
    pkgs.runCommand "windows-vm-app-${id}-desktop" { } ''
      install -d "$out/share/applications"
      install -m 0644 ${desktopFile} "$out/share/applications/windows-vm-${id}.desktop"
    '';

  credentialsScript = pkgs.writeShellApplication {
    name = "windows-vm-credentials";
    runtimeInputs = [ pkgs.coreutils ];
    text = ''
      install -d -m 0755 -o root -g root /run/windows-vm

      secret_file=${lib.escapeShellArg (toString cfg.passwordFile)}
      if [[ ! -r "$secret_file" ]]; then
        echo "windows-vm: cannot read passwordFile: $secret_file" >&2
        exit 1
      fi

      umask 077
      password=$(<"$secret_file")
      if [[ -z $password ]]; then
        echo "windows-vm: passwordFile is empty: $secret_file" >&2
        exit 1
      fi
      case "$password" in
        *$'\n'* | *$'\r'*)
          echo "windows-vm: passwordFile must contain a single line: $secret_file" >&2
          exit 1
          ;;
      esac

      printf 'PASSWORD=%s\n' "$password" > ${lib.escapeShellArg passwordEnvFile}
      chmod 0600 ${lib.escapeShellArg passwordEnvFile}
      rm -f ${lib.escapeShellArg readyFile}
    '';
  };

  readyScript = pkgs.writeShellApplication {
    name = "windows-vm-ready";
    runtimeInputs = [
      config.systemd.package
      pkgs.coreutils
      pkgs.gnugrep
    ];
    text = ''
      install -d -m 0755 /run/windows-vm
      rm -f ${lib.escapeShellArg readyFile}

      # Anchor the journal scan at this unit's start so a stale "started
      # successfully" line from a previous run cannot match.
      since="@$(date +%s)"

      while systemctl is-active --quiet ${lib.escapeShellArg unitName}; do
        logs=$(journalctl -u ${lib.escapeShellArg unitName} --since "$since" --no-pager -o cat 2>/dev/null || true)
        if grep -qi 'windows started successfully' <<<"$logs"; then
          install -m 0644 /dev/null ${lib.escapeShellArg readyFile}
          break
        fi
        sleep 2
      done
    '';
  };

  rtcArguments =
    "-rtc base=localtime,clock=host"
    + optionalString pkgs.stdenv.hostPlatform.isx86_64 ",driftfix=slew";

  environment = {
    VERSION = cfg.version;
    RAM_SIZE = cfg.ramSize;
    CPU_CORES = toString cfg.cpuCores;
    DISK_SIZE = cfg.diskSize;
    USERNAME = cfg.username;
    PROTECT = "Y";
    AUTOLOGIN = if cfg.autoLogin then "Y" else "N";
    TZ =
      if cfg.timeZone != null then
        cfg.timeZone
      else if config.time.timeZone != null then
        config.time.timeZone
      else
        "UTC";
    ARGUMENTS = concatStringsSep " " ([ rtcArguments ] ++ cfg.extraArguments);
  }
  // cfg.extraEnvironment;
in
{
  options.services.windows-vm = {
    enable = mkEnableOption "a Windows 11 VM running in Docker via dockur/windows";

    version = mkOption {
      type = types.str;
      default = "11";
      description = ''
        Windows version or ISO URL passed to dockur/windows as `VERSION`.
        See the dockur/windows README for supported values.
      '';
    };

    ramSize = mkOption {
      type = types.strMatching "[0-9]+[MG]";
      default = "8G";
      example = "16G";
      description = "Amount of RAM allocated to the VM.";
    };

    cpuCores = mkOption {
      type = types.ints.between 1 128;
      default = 4;
      description = "Number of virtual CPU cores allocated to the VM.";
    };

    diskSize = mkOption {
      type = types.strMatching "[0-9]+[MG]";
      default = "64G";
      example = "128G";
      description = ''
        Virtual disk size. Increasing this later resizes the disk, but the
        partition still needs to be extended from inside Windows.
      '';
    };

    username = mkOption {
      type = types.strMatching "[A-Za-z0-9_-]{1,20}";
      default = "docker";
      description = "Windows account created during installation and used for RDP.";
    };

    passwordFile = mkOption {
      type = types.nullOr types.path;
      default = null;
      example = "/run/secrets/windows-vm-password";
      description = ''
        File containing the Windows password as a single line, read at service
        start. It must be readable by the users who run {command}`windows-vm launch`
        (for example an agenix or sops-nix secret owned by that user) and by root.

        Do not point this at a file in the Nix store. If unset, dockur/windows'
        default password `admin` is used.
      '';
    };

    storageDir = mkOption {
      type = types.path;
      default = "/var/lib/windows-vm/storage";
      description = "Host directory holding the VM's virtual disk (mounted at `/storage`).";
    };

    sharedDir = mkOption {
      type = types.path;
      default = "/var/lib/windows-vm/shared";
      description = ''
        Host directory shared with Windows as the `Shared` folder and `Z:` drive
        (mounted at `/shared`).
      '';
    };

    sharedDirMode = mkOption {
      type = types.strMatching "[0-7]{4}";
      default = "0777";
      description = "Permissions for {option}`sharedDir` when created by tmpfiles.";
    };

    sharedDirUser = mkOption {
      type = types.str;
      default = "root";
      description = "Owner for {option}`sharedDir` when created by tmpfiles.";
    };

    sharedDirGroup = mkOption {
      type = types.str;
      default = "root";
      description = "Group for {option}`sharedDir` when created by tmpfiles.";
    };

    webPort = mkOption {
      type = types.port;
      default = 8006;
      description = "Localhost port for the dockur/windows web console (container port 8006).";
    };

    rdpPort = mkOption {
      type = types.port;
      default = 3389;
      description = "Localhost port for RDP (container port 3389).";
    };

    timeZone = mkOption {
      type = types.nullOr types.str;
      default = null;
      example = "Europe/Copenhagen";
      description = "Timezone passed to the VM. Defaults to {option}`time.timeZone`.";
    };

    autoStart = mkOption {
      type = types.bool;
      default = false;
      description = ''
        Start the VM automatically at boot. By default it starts on demand from
        {command}`windows-vm launch` or {command}`windows-vm start`, matching
        Omarchy's behavior.
      '';
    };

    autoLogin = mkOption {
      type = types.bool;
      default = false;
      description = ''
        Log the Windows user in automatically at boot. This defaults to false:
        an active unlocked console session makes Windows 11 reject RemoteApp
        logons. Full RDP sessions work either way.
      '';
    };

    extraEnvironment = mkOption {
      type = types.attrsOf types.str;
      default = { };
      example = {
        LANGUAGE = "German";
      };
      description = ''
        Extra environment variables for the dockur/windows container. Values
        here are placed in the Nix store, so do not put secrets in this option.
      '';
    };

    extraArguments = mkOption {
      type = types.listOf types.str;
      default = [ ];
      example = [
        "-device"
        "usb-host,vendorid=0x1234,productid=0x5678"
      ];
      description = ''
        Extra QEMU arguments appended to `ARGUMENTS`, for example for USB
        passthrough. See the dockur/windows README for details.
      '';
    };

    rdpScale = mkOption {
      type = types.nullOr (
        types.enum [
          "100"
          "140"
          "180"
        ]
      );
      default = null;
      description = "Optional FreeRDP display scale factor.";
    };

    rdpExtraArgs = mkOption {
      type = types.listOf types.str;
      default = [ ];
      example = [
        "/f"
        "/size:1920x1080"
      ];
      description = "Extra arguments passed to {command}`xfreerdp`.";
    };

    desktopEntry = mkOption {
      type = types.bool;
      default = true;
      description = "Install a desktop entry named Windows that runs `windows-vm launch`.";
    };

    remoteApp = {
      enable = mkOption {
        type = types.bool;
        default = true;
        description = ''
          Configure Windows to allow RemoteApp (RAIL) sessions during the
          automatic installation and enable `windows-vm app` support.

          This only affects a fresh Windows installation. For an existing VM,
          run `windows-vm remoteapp-setup` and execute the generated script
          inside Windows as administrator once.
        '';
      };

      client = mkOption {
        type = types.enum [
          "auto"
          "sdl"
          "x11"
        ];
        default = "auto";
        description = ''
          FreeRDP client used by `windows-vm app`. `auto` uses `sdl-freerdp`
          with native Wayland windows in a Wayland session and `xfreerdp`
          otherwise. `sdl` forces the SDL client; `x11` forces `xfreerdp`.
        '';
      };

      extraArgs = mkOption {
        type = types.listOf types.str;
        default = [ ];
        example = [
          "/mouse:relative:on"
          "/mouse:grab:on"
        ];
        description = "Extra FreeRDP arguments passed to RemoteApp sessions.";
      };

      apps = mkOption {
        type = types.attrsOf (
          types.submodule (
            { name, ... }:
            {
              options = {
                name = mkOption {
                  type = types.str;
                  default = name;
                  description = "Display name for the desktop entry and RemoteApp window.";
                };

                program = mkOption {
                  type = types.str;
                  example = "C:\\Windows\\System32\\notepad.exe";
                  description = ''
                    Windows executable path, or a bare command name (which is
                    passed to the Windows shell as `||<name>`).
                  '';
                };

                args = mkOption {
                  type = types.listOf types.str;
                  default = [ ];
                  example = [
                    "C:\\Users\\docker\\Documents\\example.txt"
                  ];
                  description = "Arguments passed to the Windows application.";
                };

                wmClass = mkOption {
                  type = types.nullOr types.str;
                  default = null;
                  description = "Window WM_CLASS/StartupWMClass; defaults to `windows-vm-<id>`.";
                };

                icon = mkOption {
                  type = types.nullOr types.str;
                  default = null;
                  description = "Desktop icon name or path; defaults to `windows-vm`.";
                };

                categories = mkOption {
                  type = types.listOf types.str;
                  default = [ "Utility" ];
                  description = "Desktop entry categories.";
                };

                terminal = mkOption {
                  type = types.bool;
                  default = false;
                  description = "Whether the desktop entry should run in a terminal.";
                };
              };
            }
          )
        );
        default = { };
        example = literalExpression ''
          {
            notepad = {
              name = "Notepad";
              program = "C:\\Windows\\System32\\notepad.exe";
              icon = "accessories-text-editor";
            };
            explorer = {
              name = "File Explorer";
              program = "C:\\Windows\\explorer.exe";
            };
          }
        '';
        description = ''
          Windows applications to expose as desktop entries. Each entry runs
          {command}`windows-vm app` with RemoteApp, so the application window
          is managed natively by the Linux compositor.
        '';
      };
    };

    allowedUsers = mkOption {
      type = types.listOf types.str;
      default = [ ];
      example = [
        "alice"
      ];
      description = ''
        Users allowed by polkit to start and stop the VM unit without
        authentication. Members of this list can still only manage this one
        systemd unit. Without this, starting and stopping asks for
        authorization through polkit (or requires running the command as
        root/with sudo).
      '';
    };

    package = mkOption {
      type = types.package;
      default = vmPackage;
      defaultText = literalExpression "pkgs.callPackage ./package.nix { ... }";
      description = "The {command}`windows-vm` CLI package to install.";
    };
  };

  config = mkIf cfg.enable {
    warnings =
      optional (cfg.passwordFile == null) ''
        services.windows-vm.passwordFile is not set; the Windows account
        "${cfg.username}" will use dockur/windows' default password "admin".
        Set passwordFile to a runtime secret for anything but a throwaway VM.
      ''
      ++ optional (cfg.remoteApp.enable && cfg.autoLogin) ''
        services.windows-vm.autoLogin is enabled together with RemoteApp;
        Windows 11 may reject RemoteApp logons while the console session is
        logged in automatically. Set autoLogin = false for reliable
        `windows-vm app` sessions.
      '';

    assertions = [
      {
        assertion = config.virtualisation.oci-containers.backend == "docker";
        message = "services.windows-vm requires virtualisation.oci-containers.backend = \"docker\".";
      }
      {
        assertion = config.virtualisation.docker.enable;
        message = "services.windows-vm requires virtualisation.docker.enable = true.";
      }
      {
        assertion =
          cfg.storageDir != cfg.sharedDir
          && cfg.storageDir != "/"
          && cfg.sharedDir != "/"
          && !(lib.hasPrefix "${toString cfg.storageDir}/" (toString cfg.sharedDir))
          && !(lib.hasPrefix "${toString cfg.sharedDir}/" (toString cfg.storageDir));
        message = "services.windows-vm.storageDir and sharedDir must be distinct, non-root directories that do not contain one another.";
      }
    ];

    virtualisation.docker.enable = mkDefault true;
    virtualisation.oci-containers.backend = mkDefault "docker";

    virtualisation.oci-containers.containers.${containerName} = {
      image = "dockurr/windows";
      serviceName = serviceName;
      autoStart = cfg.autoStart;
      autoRemoveOnStop = true;
      environment = environment;
      environmentFiles = optional (cfg.passwordFile != null) passwordEnvFile;
      ports = [
        "127.0.0.1:${toString cfg.webPort}:8006"
        "127.0.0.1:${toString cfg.rdpPort}:3389/tcp"
        "127.0.0.1:${toString cfg.rdpPort}:3389/udp"
      ];
      volumes = [
        "${toString cfg.storageDir}:/storage"
        "${toString cfg.sharedDir}:/shared"
      ]
      ++ optional cfg.remoteApp.enable "${remoteAppOemDir}:/oem:ro";
      devices = [
        "/dev/kvm"
        "/dev/net/tun"
      ];
      capabilities = {
        NET_ADMIN = true;
      };
      extraOptions = [
        "--stop-timeout"
        "120"
      ];
    };

    systemd.tmpfiles.settings.windows-vm = {
      "/run/windows-vm".d = {
        mode = "0755";
        user = "root";
        group = "root";
      };
      "${toString cfg.storageDir}".d = {
        mode = "0700";
        user = "root";
        group = "root";
      };
      "${toString cfg.sharedDir}".d = {
        mode = cfg.sharedDirMode;
        user = cfg.sharedDirUser;
        group = cfg.sharedDirGroup;
      };
    };

    systemd.services.windows-vm-credentials = mkIf (cfg.passwordFile != null) {
      description = "Write the Windows VM credentials environment file";
      requiredBy = [ unitName ];
      before = [ unitName ];
      path = [ pkgs.coreutils ];
      serviceConfig = {
        Type = "oneshot";
      };
      script = "${credentialsScript}/bin/windows-vm-credentials";
    };

    systemd.services.windows-vm-ready = {
      description = "Wait for the Windows VM to report that it started";
      wantedBy = [ unitName ];
      bindsTo = [ unitName ];
      after = [ unitName ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        ExecStart = "${readyScript}/bin/windows-vm-ready";
        ExecStopPost = "${pkgs.coreutils}/bin/rm -f ${lib.escapeShellArg readyFile}";
      };
    };

    security.polkit.enable = mkDefault true;
    security.polkit.extraConfig = mkIf (cfg.allowedUsers != [ ]) ''
      polkit.addRule(function(action, subject) {
        if (action.id == "org.freedesktop.systemd1.manage-units" &&
            action.lookup("unit") == ${builtins.toJSON unitName} &&
            ${builtins.toJSON cfg.allowedUsers}.indexOf(subject.user) != -1) {
          return polkit.Result.YES;
        }
      });
    '';

    environment.systemPackages = [
      cfg.package
    ]
    ++ lib.mapAttrsToList (id: app: mkRemoteApp id app) cfg.remoteApp.apps;
  };
}
