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
          eval = nixpkgs.lib.nixosSystem {
            system = pkgs.stdenv.hostPlatform.system;
            modules = [
              self.nixosModules.default
              {
                services.windows-vm = {
                  enable = true;
                  passwordFile = "/run/secrets/windows-vm-password";
                };
                system.stateVersion = nixpkgs.lib.trivial.release;
              }
            ];
          };
        in
        pkgs.writeText "windows-vm-module-eval.json" (
          builtins.toJSON {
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
          }
        );
    in
    {
      nixosModules.default = ./module.nix;
      nixosModules.windows-vm = ./module.nix;

      packages = forAllSystems (pkgs: {
        default = pkgs.callPackage ./package.nix { };
        windows-vm = pkgs.callPackage ./package.nix { };
      });

      formatter = forAllSystems (pkgs: pkgs.nixfmt);

      checks = forAllSystems (pkgs: {
        package = self.packages.${pkgs.stdenv.hostPlatform.system}.default;
        module-eval = moduleCheck pkgs;
      });
    };
}
