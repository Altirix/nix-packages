{ callPackage, src }:

# Switchboard, the MCP gateway that gives each agent session its own server process, workspace and git branch
# (Altirix/switchboard). Its package and NixOS module come from its own repository, the flake input `switchboard`,
# so this repo keeps no copy of them. See README.md.
#
# To bump: move the input's tag in flake.nix (github:Altirix/switchboard/v<version>) and `version` below together,
# then `nix flake lock --update-input switchboard` and build (nix build .#switchboard).
callPackage "${src}/nix/package.nix" { version = "0.8.0-pre"; }
