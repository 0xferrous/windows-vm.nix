{
  lib,
  runCommand,
  writeShellApplication,
  writeText,
  freerdp,
  gnugrep,
  coreutils,
  systemd,
  serviceName ? "docker-windows-vm.service",
  username ? "docker",
  passwordFile ? null,
  storageDir ? "/var/lib/windows-vm/storage",
  sharedDir ? "/var/lib/windows-vm/shared",
  webPort ? 8006,
  rdpPort ? 3389,
  rdpScale ? null,
  rdpExtraArgs ? [ ],
  remoteAppClient ? "auto",
  remoteAppExtraArgs ? [ ],
  readyFile ? "/run/windows-vm/ready",
  waitTimeout ? 120,
  desktopEntry ? true,
  version ? "0.1.0",
}:

let
  krb5Conf = writeText "windows-vm-krb5.conf" ''
    [libdefaults]
      dns_lookup_kdc = false
      dns_lookup_realm = false
  '';

  remoteAppSetupBat = writeText "windows-vm-remoteapp-setup.bat" (
    lib.replaceStrings [ "\n" ] [ "\r\n" ] (builtins.readFile ./assets/remoteapp-setup.bat)
  );

  configuration = ''
    readonly SERVICE=${lib.escapeShellArg serviceName}
    readonly WIN_USER=${lib.escapeShellArg username}
    readonly PASSWORD_FILE=${
      lib.escapeShellArg (if passwordFile == null then "" else toString passwordFile)
    }
    readonly STORAGE_DIR=${lib.escapeShellArg (toString storageDir)}
    readonly SHARED_DIR=${lib.escapeShellArg (toString sharedDir)}
    readonly WEB_PORT=${toString webPort}
    readonly RDP_PORT=${toString rdpPort}
    readonly RDP_SCALE=${lib.escapeShellArg (if rdpScale == null then "" else rdpScale)}
    readonly READY_FILE=${lib.escapeShellArg readyFile}
    readonly WAIT_TIMEOUT=${toString waitTimeout}
    readonly KRB5_CONF=${lib.escapeShellArg (toString krb5Conf)}
    readonly REMOTEAPP_CLIENT=${lib.escapeShellArg remoteAppClient}
    readonly REMOTEAPP_SETUP_BAT=${lib.escapeShellArg (toString remoteAppSetupBat)}
    RDP_EXTRA_ARGS=(${lib.concatMapStringsSep " " lib.escapeShellArg rdpExtraArgs})
    readonly RDP_EXTRA_ARGS
    REMOTEAPP_EXTRA_ARGS=(${lib.concatMapStringsSep " " lib.escapeShellArg remoteAppExtraArgs})
    readonly REMOTEAPP_EXTRA_ARGS
  '';

  cli = writeShellApplication {
    name = "windows-vm";
    runtimeInputs = [
      freerdp
      gnugrep
      coreutils
      systemd
    ];
    text = configuration + builtins.readFile ./scripts/windows-vm.sh;
    meta = {
      description = "Start, stop, inspect and connect to the dockur/windows VM";
      mainProgram = "windows-vm";
      license = lib.licenses.mit;
      platforms = lib.platforms.linux;
    };
  };

  desktopFile = writeText "windows-vm.desktop" ''
    [Desktop Entry]
    Name=Windows
    Comment=Start the Windows VM and connect with RDP
    Exec=windows-vm launch
    Icon=windows-vm
    Terminal=false
    Type=Application
    Categories=System;Virtualization;
    StartupNotify=true
  '';
in
runCommand "windows-vm-${version}"
  {
    meta = cli.meta;
  }
  (
    ''
      install -d $out/bin
      ln -s ${cli}/bin/windows-vm $out/bin/windows-vm
    ''
    + lib.optionalString desktopEntry ''
      install -d $out/share/applications $out/share/icons/hicolor/scalable/apps
      install -m 0644 ${desktopFile} $out/share/applications/windows-vm.desktop
      install -m 0644 ${./assets/windows-vm.svg} $out/share/icons/hicolor/scalable/apps/windows-vm.svg
    ''
  )
