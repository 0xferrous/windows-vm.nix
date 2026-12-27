{
  description = "NixOS module for running a Windows 11 VM in Docker with dockur/windows";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    nix-options-search = {
      url = "github:nixbld/nix-options-search";
      flake = false;
    };
  };

  outputs =
    {
      self,
      nixpkgs,
      nix-options-search,
    }:
    let
      systems = [
        "x86_64-linux"
        "aarch64-linux"
      ];
      forAllSystems = f: nixpkgs.lib.genAttrs systems (system: f nixpkgs.legacyPackages.${system});

      repoUrl = "https://github.com/0xferrous/windows-vm.nix";
      siteBasePath = "/windows-vm.nix/";

      optionSite =
        pkgs:
        let
          lib = nixpkgs.lib;
          mkModuleDocs = import "${nix-options-search}/lib/mkModuleDocs.nix";
          mkOptionsData = import "${nix-options-search}/lib/mkOptionsData.nix";
          mkNamespaceFilter = import "${nix-options-search}/lib/mkNamespaceFilter.nix" {
            inherit pkgs lib;
          };
          mkSvelteFrontend = import "${nix-options-search}/lib/mkSvelteFrontend.nix";

          docs = (mkModuleDocs { inherit pkgs lib; }) {
            modules = [ ./module.nix ];
            class = "nixos";
            title = "windows-vm.nix";
            subtitle = "NixOS module options";
            variablelistId = "windows-vm-options";
            optionIdPrefix = "opt-";
            filterOption = mkNamespaceFilter {
              includeNamespaces = [
                [
                  "services"
                  "windows-vm"
                ]
              ];
            };
          };

          data = (mkOptionsData { inherit pkgs; }) {
            moduleDocs = docs;
            releaseName = "main";
            sourceName = "windows-vm.nix";
            declarationUrlPrefixes = {
              "file://${builtins.unsafeDiscardStringContext self.outPath}/" = "${repoUrl}/blob/main/";
            };
          };

          frontend = (mkSvelteFrontend { inherit pkgs lib; }) {
            src = "${nix-options-search}/svelte-frontend";
            pname = "windows-vm-options-site";
            basePath = siteBasePath;
            npmDepsHash = "sha256-MiK7O2dV35Ro1shjtrcnRinVS/31yKGTl5Jlfg+Po+M=";
            optionsDatasets = [
              {
                source = "windows-vm.nix";
                version = "main";
                path = "${data}/options-main.json";
              }
            ];
          };

          localFrontend = (mkSvelteFrontend { inherit pkgs lib; }) {
            src = "${nix-options-search}/svelte-frontend";
            pname = "windows-vm-options-site-local";
            basePath = "/";
            npmDepsHash = "sha256-MiK7O2dV35Ro1shjtrcnRinVS/31yKGTl5Jlfg+Po+M=";
            optionsDatasets = [
              {
                source = "windows-vm.nix";
                version = "main";
                path = "${data}/options-main.json";
              }
            ];
          };

          serve = pkgs.writeShellApplication {
            name = "serve-options-site";
            runtimeInputs = [ pkgs.python3 ];
            text = ''
              cd ${localFrontend}
              exec python3 -m http.server 4445 --bind 127.0.0.1
            '';
          };
        in
        {
          inherit
            docs
            data
            frontend
            localFrontend
            serve
            ;
        };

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
        options-site = (optionSite pkgs).frontend;
        options-site-local = (optionSite pkgs).localFrontend;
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
        serve-options-site = {
          type = "app";
          program = "${(optionSite pkgs).serve}/bin/serve-options-site";
          meta.description = "Serve the module option search site locally on port 4445";
        };
      });

      formatter = forAllSystems (pkgs: pkgs.nixfmt);

      checks = forAllSystems (
        pkgs:
        let
          site = optionSite pkgs;
        in
        {
          package = self.packages.${pkgs.stdenv.hostPlatform.system}.default;
          module-eval = moduleCheck pkgs;
          options-site =
            pkgs.runCommand "windows-vm-options-site-check"
              {
                nativeBuildInputs = [ pkgs.python3 ];
              }
              ''
                test -f ${site.frontend}/index.html
                test -f ${site.frontend}/data/ui-config.json
                test -f ${site.frontend}/data/windows-vm.nix-main.json
                python3 - ${site.data}/options-main.json <<'PY'
                import json, sys
                data = json.load(open(sys.argv[1]))
                options = data["options"]
                assert options, "no options extracted"
                assert all(o["title"].startswith("services.windows-vm") for o in options), "option outside services.windows-vm"
                assert any(o["title"] == "services.windows-vm.enable" for o in options), "missing enable option"
                assert any(o["title"] == "services.windows-vm.remoteApp.apps" for o in options), "missing remoteApp.apps option"
                assert all(
                    decl["url"].startswith("https://")
                    for option in options
                    for decl in option.get("declarations", [])
                ), "non-https declaration URL"
                print(f"{len(options)} options verified")
                PY
                touch $out
              '';
        }
      );
    };
}
