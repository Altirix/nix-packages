# The check of forwarded-for.sh as a derivation: what X-Forwarded-For the API gets from Caddy with the site of
# caddy.nix, for clients that connect to Caddy and for a proxy in front of it (module.nix, trustedProxies). Runs in
# the normal build sandbox, on loopback addresses.
{ pkgs, server, web }:
let
  site = behindProxy: pkgs.callPackage ./caddy.nix { } {
    configDir = "${server}/share/balance";
    # Not the API: a Caddy site of the check that answers with the header it got.
    upstream = "127.0.0.1:18787";
    webRoot = web;
    inherit behindProxy;
  };
in
pkgs.runCommand "balance-forwarded-for"
  {
    nativeBuildInputs = [
      pkgs.caddy
      pkgs.curl
    ];
    direct = site false;
    proxied = site true;
  }
  (builtins.readFile ./forwarded-for.sh)
