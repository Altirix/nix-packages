# The smoke test of smoke.sh as a derivation: it builds when the packages start and answer as the module
# would run them. Runs in the normal build sandbox, so it needs no KVM. `groupCreation` picks the API's mode, `demo`
# the public demo group switch (DEMO_GROUP) of the API, balance-admin and the worker, `limitsFile` the limits file the
# programs read (null: the package's).
{
  pkgs,
  server,
  web,
  groupCreation ? "open",
  demo ? "off",
  limitsFile ? null,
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
    inherit site groupCreation demo web;
    backup = ./backup.sh;
    share = "${server}/share/balance";
    limits = if limitsFile == null then "${server}/share/balance/limits.json" else limitsFile;
  }
  (builtins.readFile ./smoke.sh)
