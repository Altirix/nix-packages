# ContextHole on NixOS

ContextHole is a honeypot that keeps AI attack agents busy. Upstream:
[Altirix/ContextHole](https://github.com/Altirix/ContextHole).

| Output | What it is |
|---|---|
| `packages.x86_64-linux.contexthole`, `packages.aarch64-linux.contexthole` | The binary, built by upstream's `nix/package.nix` at the pinned commit |
| `nixosModules.contexthole` | Upstream's module (`services.contexthole`), with this flake's package as default |

The source is the flake input `contexthole`, pinned to the commit of a release. This repo holds no copy of the module.
The ARM package is there because a trap may run on a rented ARM server. No other package here has one.

## Use

```nix
{
  imports = [ inputs.nix-packages.nixosModules.contexthole ];

  services.contexthole = {
    enable = true;
    openFirewall = true;
  };
}
```

Read upstream's `docs/EXPOSE.md` before you put it on the internet, and `docs/PANEL.md` to run the dashboard on another
machine.

## Bump

1. Change the commit in `flake.nix` and `version` in `default.nix`.
2. Update the lock and build:

   ```sh
   nix flake update contexthole
   nix build .#contexthole
   ```
