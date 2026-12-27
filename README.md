# windows-vm.nix

A NixOS module that runs a Windows 11 VM in Docker using
[dockur/windows](https://github.com/dockur/windows) and connects to it with
FreeRDP — the same approach [Omarchy](https://github.com/basecamp/omarchy) uses
for its Windows VM (`omarchy-windows-vm`), packaged as a declarative NixOS
module.

- KVM-accelerated Windows 11 Pro VM in a Docker container
- Web console on `127.0.0.1:8006` for the initial unattended installation
- RDP on `127.0.0.1:3389` with sound, microphone, clipboard, dynamic resolution
  and HiDPI scaling
- Data lives in `storageDir` (default `/var/lib/windows-vm/storage`); a shared
  folder in `sharedDir` (default `/var/lib/windows-vm/shared`) appears inside
  Windows as `Shared` / `Z:`
- VM starts on demand and stops when the RDP session closes (unless
  `--keep-alive` is given)
- Seamless Windows applications via RDP RemoteApp (RAIL): individual Windows
  windows appear natively on Linux, with native Wayland windows through
  FreeRDP's SDL client and X11 fallback
- Password is read from a runtime secret file, not copied into the Nix store
- Optional polkit rule to let selected users start/stop the VM without
  authentication
- `windows-vm key` prints the OEM product key from firmware, like
  `omarchy windows key`

## Requirements

- NixOS on `x86_64-linux` or `aarch64-linux`
- Hardware virtualization (`/dev/kvm`); on x86 enable VT-x/AMD-V in firmware,
  on aarch64 the kernel must boot at EL2
- Docker (the module enables `virtualisation.docker` by default)
- Around `diskSize` + 10 GB of free space in `storageDir` for the Windows image
  and installer ISO
- No GPU passthrough: fine for Office and regular desktop apps, not for games
  or video editing

## Usage

Add the flake as an input and import the module:

```nix
{
  inputs.windows-vm.url = "github:0xferrous/windows-vm.nix";

  outputs = { nixpkgs, windows-vm, ... }: {
    nixosConfigurations.myhost = nixpkgs.lib.nixosSystem {
      system = "x86_64-linux";
      modules = [
        ./configuration.nix
        windows-vm.nixosModules.default
        {
          services.windows-vm = {
            enable = true;
            passwordFile = "/run/secrets/windows-vm-password";
            ramSize = "8G";
            cpuCores = 4;
            diskSize = "64G";
          };
        }
      ];
    };
  };
}
```

`passwordFile` must contain the Windows password as a single line and be
readable at runtime by root and by users who run `windows-vm launch` or
`windows-vm app` (for example an agenix/sops-nix secret owned by that user).
It is copied into
`/run/windows-vm/password.env` at VM start with mode `0600`. If `passwordFile`
is left unset, dockur/windows' default password `admin` is used (with a NixOS
evaluation warning) — only suitable for a throwaway VM.

The account is created when Windows installs. If you change the password
inside Windows later, update `passwordFile` to match or RDP login will fail.

### First start

```bash
# Start the VM without waiting (first install takes 10-15 minutes)
windows-vm start

# Watch the unattended installation in the web console:
windows-vm console       # opens http://127.0.0.1:8006/ or prints the URL
# The web console also asks for the same Windows username and password.
```

Once Windows has finished installing:

```bash
windows-vm launch          # start if needed, connect via RDP, stop when RDP closes
windows-vm launch -k       # keep the VM running after RDP closes
windows-vm status          # state, RDP/web endpoints, directories
windows-vm stop
windows-vm key             # OEM key from firmware (if the machine shipped with Windows)
```

A desktop entry named **Windows** is installed by default and runs
`windows-vm launch`. In a Wayland session it opens as a native Wayland window
using FreeRDP SDL; on X11 it uses `xfreerdp`.

### Seamless Windows applications (RemoteApp)

Instead of forwarding the entire Windows desktop, `windows-vm app` opens a
single Windows application as a Linux-managed window using RDP RemoteApp
(RAIL). On Wayland it uses FreeRDP's SDL client with native Wayland support
(`SDL_VIDEODRIVER=wayland`); on X11 it uses `xfreerdp`. The windows are ordinary
compositor windows: they can be tiled, resized, focused and switched like any
other Linux window.

```bash
windows-vm app C:\Windows\System32\notepad.exe
windows-vm app --name "File Explorer" C:\Windows\explorer.exe
windows-vm app notepad   # bare names are passed as ||notepad
windows-vm app --stop C:\Windows\System32\notepad.exe  # stop VM when it closes
```

`remoteApp.enable` (default `true`) adds an OEM `install.bat` to the dockur
container, so fresh Windows installations automatically allow RemoteApp
sessions. It only affects a fresh install. If Windows is already installed,
run once:

```bash
windows-vm remoteapp-setup
```

This copies `windows-vm-remoteapp-setup.bat` into `sharedDir`. Inside Windows,
run that file from `Z:\windows-vm-remoteapp-setup.bat` (or
`\\host.lan\Data\...`) once as administrator; it self-elevates, enables
RemoteApp, and disables automatic console logon (`AutoAdminLogon=0`). Log off or
reboot Windows afterward so no unlocked console session is active.

Windows 11 client rejects RemoteApp logons while the same user has an active,
unlocked console session. For that reason `autoLogin` defaults to `false`; if
you enable `autoLogin = true`, `windows-vm app` may fail until you log off the
console session. Full RDP (`windows-vm launch`) works either way.

By default `app` leaves the VM running after the application window closes so
you can open several apps; use `windows-vm stop` when done, or pass `--stop` to
stop the VM when that app exits.

Apps can be declared declaratively and will get desktop entries:

```nix
services.windows-vm.remoteApp.apps = {
  notepad = {
    name = "Notepad";
    program = "C:\\Windows\\System32\\notepad.exe";
    icon = "accessories-text-editor";
    categories = [ "Utility" "Windows" ];
  };
  explorer = {
    name = "File Explorer";
    program = "C:\\Windows\\explorer.exe";
  };
};
```

Each entry launches `windows-vm app` with a dedicated window class
(`windows-vm-<id>` by default). Use `remoteApp.client = "sdl"` or `"x11"` to
force a client, and `remoteApp.extraArgs` for per-app FreeRDP flags.

Note: FreeRDP's `/app` parser rejects commas and quotes in program paths and
arguments; the CLI reports an error for those inputs.

## Options

All options are under `services.windows-vm`. They are also browsable and
searchable at the generated options site:
[0xferrous.github.io/windows-vm.nix](https://0xferrous.github.io/windows-vm.nix/).

| Option | Default | Description |
| --- | --- | --- |
| `enable` | `false` | Enable the VM module. |
| `version` | `"11"` | Windows version or ISO URL passed to dockur/windows. |
| `ramSize` | `"8G"` | RAM allocated to the VM. |
| `cpuCores` | `4` | Virtual CPU cores. |
| `diskSize` | `"64G"` | Virtual disk size (growing it later needs a resize inside Windows). |
| `username` | `"docker"` | Windows account created during installation and used for RDP. |
| `passwordFile` | `null` | Runtime file containing the Windows password. `null` means dockur's default `admin`. |
| `storageDir` | `"/var/lib/windows-vm/storage"` | VM disk directory (`/storage` in the container). |
| `sharedDir` | `"/var/lib/windows-vm/shared"` | Shared folder (`/shared` in the container). |
| `sharedDirMode` | `"0777"` | Mode for `sharedDir` created by tmpfiles. |
| `sharedDirUser` / `sharedDirGroup` | `"root"` / `"root"` | Ownership for `sharedDir` created by tmpfiles. |
| `webPort` | `8006` | Localhost port for the web console. |
| `rdpPort` | `3389` | Localhost port for RDP. |
| `timeZone` | `null` | VM timezone; defaults to `time.timeZone`. |
| `autoStart` | `false` | Start the VM at boot (like other NixOS services). |
| `autoLogin` | `false` | Automatically log the Windows user in at boot. Keep false for RemoteApp. |
| `extraEnvironment` | `{}` | Extra dockur/windows environment variables (non-secret values only). |
| `extraArguments` | `[]` | Extra QEMU arguments appended to `ARGUMENTS` (e.g. USB passthrough). |
| `rdpScale` | `null` | FreeRDP scale factor (`"100"`, `"140"`, or `"180"`). |
| `rdpExtraArgs` | `[]` | Extra arguments passed to `xfreerdp`. |
| `desktopEntry` | `true` | Install the **Windows** desktop entry. |
| `remoteApp.enable` | `true` | Enable RemoteApp in fresh installs via dockur's `/oem/install.bat`. |
| `remoteApp.client` | `"auto"` | RemoteApp client: `"auto"` (SDL Wayland / xfreerdp X11), `"sdl"`, or `"x11"`. |
| `remoteApp.extraArgs` | `[]` | Extra FreeRDP arguments for `windows-vm app` sessions. |
| `remoteApp.apps` | `{}` | Declarative Windows apps to expose as desktop entries. |
| `allowedUsers` | `[]` | Users allowed by polkit to start/stop the VM unit without authentication. |
| `package` | built package | Override the `windows-vm` CLI package. |

### Sharing files

Linux writes to `sharedDir`; Windows sees the same directory as `Shared` on the
desktop and `Z:`. The default `/var/lib/windows-vm/shared` is created mode
`0777` so any local user can use it out of the box. To restrict it:

```nix
services.windows-vm = {
  sharedDir = "/home/alice/Windows";
  sharedDirMode = "0755";
  sharedDirUser = "alice";
  sharedDirGroup = "users";
};
```

`storageDir` and `sharedDir` must be distinct and must not contain each other.

### Authorization

The container is managed by the systemd unit `docker-windows-vm.service`.
Starting and stopping it normally requires authorization through polkit, or
running the command as root / with `sudo`. From a terminal the CLI falls back
to `sudo`, from a desktop launcher it uses `pkexec`.

To make `windows-vm start/launch/stop` work without a password for specific
users:

```nix
services.windows-vm.allowedUsers = [ "alice" ];
```

This installs a polkit rule allowing those users to manage only
`docker-windows-vm.service`.

## How it works

- `virtualisation.oci-containers` runs `dockurr/windows` with
  `/dev/kvm`, `/dev/net/tun`, `NET_ADMIN`, and localhost-only port mappings.
- The container's `/storage` and `/shared` are bind-mounted from `storageDir`
  and `sharedDir`; the compose-like configuration is fixed by Nix, so users
  cannot edit it to mount arbitrary paths.
- When `remoteApp.enable` is set, a generated OEM directory is mounted at
  `/oem` with an `install.bat` that disables the Windows RemoteApp allowlist
  during unattended installation. `windows-vm app` uses FreeRDP's `/app:`
  RemoteApp (RAIL) support with `sdl-freerdp` on Wayland or `xfreerdp` on X11;
  `remoteApp.apps` generates desktop entries and per-app launchers.
- For an existing Windows installation, `windows-vm remoteapp-setup` copies a
  self-elevating batch script to `sharedDir` to apply the same registry keys.
- A `windows-vm-credentials` oneshot writes `/run/windows-vm/password.env`
  from `passwordFile` immediately before the container starts.
- A `windows-vm-ready` oneshot follows the service journal and creates
  `/run/windows-vm/ready` once dockur reports `Windows started successfully`,
  mirroring Omarchy's readiness probe. The ready marker is removed when the VM
  stops.
- `windows-vm launch` starts the unit if needed, waits for the ready marker up
  to `waitTimeout` (120 s), then runs FreeRDP (SDL on Wayland, `xfreerdp` otherwise) with the credentials passed on
  stdin via `/args-from:stdin` so the password never appears in the process
  list. When RDP closes the VM is stopped unless `-k`/`--keep-alive` was given.
- Like Omarchy, a minimal `krb5.conf` is used so FreeRDP 3 goes straight to NTLM
  instead of trying the MIT sample Kerberos realm.

## Differences from Omarchy

- Paths are system-wide (`/var/lib/windows-vm/...`) instead of per-user
  `~/.windows` / `~/Windows`; use `storageDir`/`sharedDir` options if you want
  home-directory paths.
- The configuration is declarative Nix instead of a generated Docker Compose
  file.
- Password is sourced from a runtime secret file instead of a compose file.
- Omarchy's mount-inode pinning against unprivileged symlink swaps is replaced
  by the NixOS module's root-owned, immutable store-generated container
  definition; `storageDir`/`sharedDir` paths come from the trusted system
  configuration.
- Adds RemoteApp (RAIL) support for launching individual Windows applications
  as native Linux windows, which Omarchy's VM helper does not provide.

## Option search site

The module options are published as a searchable static site on GitHub Pages
using [nix-options-search](https://github.com/nixbld/nix-options-search). The
site is generated from `module.nix` and filtered to the `services.windows-vm`
namespace.

- Live site: [0xferrous.github.io/windows-vm.nix](https://0xferrous.github.io/windows-vm.nix/)
- Build: `nix build .#options-site`
- Local preview: `nix run .#serve-options-site` then open `http://127.0.0.1:4445/`
- Deployment: `.github/workflows/pages.yml` builds `.#options-site` on pushes to
  `main`/`master` and deploys it via GitHub Pages.

If the repository is renamed or forked, update `repoUrl` and `siteBasePath` in
`flake.nix` so declaration links and asset paths match the new location.

## Development

```bash
nix build .#windows-vm
nix build .#options-site
nix flake check
nix fmt flake.nix module.nix package.nix
```

## License

MIT
