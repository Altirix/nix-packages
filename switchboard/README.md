# Switchboard on NixOS

Switchboard is one MCP address for many agents. It starts one copy of an MCP server for each agent session, each in
its own workspace and on its own git branch. Upstream: [Altirix/switchboard](https://github.com/Altirix/switchboard).

| Output | What it is |
|---|---|
| `packages.x86_64-linux.switchboard` | The binary, built by upstream's `nix/package.nix` at the pinned tag |
| `nixosModules.switchboard` | Upstream's module (`services.switchboard`), with this flake's package as default |

The source is the flake input `switchboard`, pinned to a release tag. This repo holds no copy of the module.

## Use

```nix
{
  imports = [ inputs.nix-packages.nixosModules.switchboard ];

  services.switchboard.gateway = {
    enable = true;
    settings.kinds.firmware = {
      capabilities = [ "workspace" "relay" ];
      workspace = "git";
      projects = true;
      server.command = [ (lib.getExe pkgs.my-mcp-server) "--root" "{workspace}" ];
    };
  };
}
```

Every option is in upstream's `docs/nixos.md` and `docs/gateway.md`.

## Bump

1. Change the tag in `flake.nix` and `version` in `default.nix`.
2. Update the lock and build:

   ```sh
   nix flake lock --update-input switchboard
   nix build .#switchboard
   ```
