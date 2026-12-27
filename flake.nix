{
  description = "NixOS module for running a Windows 11 VM in Docker with dockur/windows";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

  outputs =
    {
      self,
      nixpkgs,
    }:
    let
      systems = [
        "x86_64-linux"
        "aarch64-linux"
      ];
      forAllSystems = f: nixpkgs.lib.genAttrs systems (system: f nixpkgs.legacyPackages.${system});

      moduleCheck =
        pkgs:
        let
          lib = nixpkgs.lib;
          eval = lib.nixosSystem {
            system = pkgs.stdenv.hostPlatform.system;
            modules = [
              self.nixosModules.default
              {
                services.windows-vm = {
                  enable = true;
                  passwordFile = "/run/secrets/windows-vm-password";
                  remoteApp.apps.notepad = {
                    name = "Notepad";
                    program = "C:\\Windows\\System32\\notepad.exe";
                  };
                };
                system.stateVersion = lib.trivial.release;
              }
            ];
          };
          oemVolume = builtins.head (
            lib.filter (
              v: lib.hasSuffix ":/oem:ro" v
            ) eval.config.virtualisation.oci-containers.containers.windows-vm.volumes
          );
          oemDir = lib.removeSuffix ":/oem:ro" oemVolume;
          notepadDesktop = builtins.head (
            builtins.filter (
              p: (p.name or "") == "windows-vm-app-notepad-desktop"
            ) eval.config.environment.systemPackages
          );
          configJson = builtins.toJSON {
            container = {
              inherit (eval.config.virtualisation.oci-containers.containers.windows-vm)
                image
                volumes
                ports
                devices
                capabilities
                environment
                environmentFiles
                serviceName
                autoStart
                ;
            };
            credentials = {
              inherit (eval.config.systemd.services.windows-vm-credentials)
                requiredBy
                before
                ;
            };
            ready = {
              inherit (eval.config.systemd.services.windows-vm-ready)
                wantedBy
                bindsTo
                after
                ;
            };
            dockerEnable = eval.config.virtualisation.docker.enable;
            backend = eval.config.virtualisation.oci-containers.backend;
          };
        in
        pkgs.runCommand "windows-vm-module-eval" { } ''
          printf '%s\n' ${lib.escapeShellArg configJson} > $out
          test -f ${oemDir}/install.bat
          grep -q 'TSAppAllowList' ${oemDir}/install.bat
          grep -q 'fAllowUnlistedRemotePrograms' ${oemDir}/install.bat
          test -f ${notepadDesktop}/share/applications/windows-vm-notepad.desktop
          grep -q '^StartupWMClass=windows-vm-notepad$' ${notepadDesktop}/share/applications/windows-vm-notepad.desktop
        '';
    in
    {
      nixosModules.default = ./module.nix;
      nixosModules.windows-vm = ./module.nix;

      packages = forAllSystems (pkgs: {
        default = pkgs.callPackage ./package.nix { };
        windows-vm = pkgs.callPackage ./package.nix { };
      });

      apps = forAllSystems (pkgs: {
        default = {
          type = "app";
          program = "${self.packages.${pkgs.stdenv.hostPlatform.system}.windows-vm}/bin/windows-vm";
          meta.description = "Start, stop, inspect and connect to the dockur/windows VM";
        };
        windows-vm = {
          type = "app";
          program = "${self.packages.${pkgs.stdenv.hostPlatform.system}.windows-vm}/bin/windows-vm";
          meta.description = "Start, stop, inspect and connect to the dockur/windows VM";
        };
      });

      formatter = forAllSystems (pkgs: pkgs.nixfmt);

      checks = forAllSystems (pkgs: {
        package = self.packages.${pkgs.stdenv.hostPlatform.system}.default;
        module-eval = moduleCheck pkgs;
      });
    };
}
