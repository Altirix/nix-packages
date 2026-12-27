# Every package, built against the nixpkgs given (flake.nix). The directories group what has to move together.
pkgs:
let
  inherit (pkgs) callPackage;
in
rec {
  # KiCad's development branch, the MCP server built against it (kicad-python's API definitions have to match its
  # revision) and the router its agents use.
  kicad-master = callPackage ./kicad/kicad-master.nix { };
  kicad-mcp-pro = callPackage ./kicad/kicad-mcp-pro.nix { kicad = kicad-master; };
  kicad-routing-tools = callPackage ./kicad/kicad-routing-tools.nix { };

  # REA and the Ghidra it takes. rea-static leaves out what runs a target for a caller (nix-config's
  # homelab.mcp.rea.dynamic picks between the two).
  rea = callPackage ./rea/rea.nix { };
  rea-static = rea.override { staticOnly = true; };
  inherit (rea) ghidra;

  # MCP servers nixpkgs lacks, and the gateway that serves stdio ones over HTTP.
  delegate-mcp = callPackage ./mcp/delegate-mcp.nix { };
  digikey-mcp = callPackage ./mcp/digikey-mcp.nix { };
  fdfdb = callPackage ./mcp/fdfdb.nix { };
  jlcpcb-mcp = callPackage ./mcp/jlcpcb-mcp.nix { };
  mcp-searxng = callPackage ./mcp/mcp-searxng.nix { };
  mcp-victorialogs = callPackage ./mcp/mcp-victorialogs.nix { };
  narsil-mcp = callPackage ./mcp/narsil-mcp.nix { };
  paperless-mcp = callPackage ./mcp/paperless-mcp.nix { };
  routeros-export-mcp = callPackage ./mcp/routeros-export-mcp.nix { };
  supergateway = callPackage ./mcp/supergateway.nix { };
  workbench-mcp = callPackage ./mcp/workbench-mcp.nix { };

  # The edge's MCP-aware proxy.
  agentgateway = callPackage ./web/agentgateway.nix { };

  # Balance, the bill splitting server, and its web app: one source and one pnpm store for both (balance/default.nix).
  inherit (callPackage ./balance { }) balance-server balance-web;

  # Finance, the investments app, built the same way (finance/default.nix).
  inherit (callPackage ./finance { }) finance-server finance-web;
}
