# The smoke test of smoke.sh as a derivation: it builds when the packages start and answer as the module
# would run them. Runs in the normal build sandbox, so it needs no KVM. `groupCreation` picks the API's mode.
{
  pkgs,
  server,
  web,
  groupCreation ? "open",
}:
let
  site = pkgs.callPackage ./caddy.nix { } {
    configDir = "${server}/share/balance";
    upstream = "127.0.0.1:18787";
    webRoot = web;
  };
in
pkgs.runCommand "balance-smoke-${groupCreation}"
  {
    nativeBuildInputs = [
      server
      pkgs.postgresql
      pkgs.caddy
      pkgs.curl
      pkgs.jq
    ];
    inherit site groupCreation web;
    share = "${server}/share/balance";
  }
  (builtins.readFile ./smoke.sh)
