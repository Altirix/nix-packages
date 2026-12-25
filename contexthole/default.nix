{ callPackage, src }:

# ContextHole, a honeypot for AI attack agents (Altirix/ContextHole). Its package and NixOS module come from its own
# repository, the flake input `contexthole`, so this repo keeps no copy of them. See README.md.
#
# To bump: move the input's tag in flake.nix (github:Altirix/ContextHole/v<version>) and `version` below together, then
# `nix flake update contexthole` and build (nix build .#contexthole).
callPackage "${src}/nix/package.nix" { version = "0.3.0"; }
