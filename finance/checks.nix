# Finance's module check (flake.nix `checks`): a host behind a proxy is evaluated, and what the module generates for it is
# looked at: the unit holds no secret, and Caddy takes the site rules. Cheap next to the packages. The rest is in the VM
# test (vm.nix).
{ self, pkgs, nixpkgs }:
let
  system = nixpkgs.lib.nixosSystem {
    inherit (pkgs.stdenv.hostPlatform) system;
    modules = [
      self.nixosModules.finance
      {
        # Enough of a host to evaluate: no boot loader or disks are built.
        boot.loader.grub.enable = false;
        fileSystems."/" = { device = "/dev/null"; fsType = "ext4"; };
        system.stateVersion = "26.05";

        services.finance = {
          enable = true;
          domain = "finance.example.org";
          https = false;
          trustedProxies = [ "192.0.2.1" ];
          credentialsKeyFile = "/run/secrets/finance-credentials-key";
          sso = {
            issuer = "https://idm.example.org/oauth2/openid/finance";
            clientSecretFile = "/run/secrets/finance-sso-secret";
            allowedGroups = [ "a@idm.example.org" "b@idm.example.org" ];
          };
        };
      }
    ];
  };
in
{
  finance-module = pkgs.runCommand "finance-module" {
    toplevel = builtins.unsafeDiscardStringContext system.config.system.build.toplevel.drvPath;
    api = system.config.systemd.units."finance-api.service".unit;
    caddyConfig = system.config.services.caddy.configFile;
    nativeBuildInputs = [ pkgs.caddy pkgs.jq ];
  } ''
    echo "system: $toplevel"
    unit="$api/finance-api.service"
    grep -q '^LoadCredential=CREDENTIALS_KEY:/run/secrets/finance-credentials-key' "$unit"
    grep -q '^Environment="TRUSTED_PROXY_HOPS=2"' "$unit"
    grep -q '^LoadCredential=SSO_CLIENT_SECRET:/run/secrets/finance-sso-secret' "$unit"
    grep -q '^Environment="SSO_ISSUER=https://idm.example.org/oauth2/openid/finance"' "$unit"
    grep -q '^Environment="SSO_ALLOWED_GROUPS=a@idm.example.org,b@idm.example.org"' "$unit"
    grep -q '^Environment="SSO_SESSION_DAYS=1"' "$unit"
    if grep -q 'CREDENTIALS_KEY=\|CLIENT_SECRET=\|EODHD' "$unit"; then exit 1; fi

    caddy adapt --config "$caddyConfig" --adapter caddyfile > adapted.json
    grep -q 'Content-Security-Policy' adapted.json
    # Plain HTTP only, and the proxy's X-Forwarded-For counts.
    jq -e '.apps.http.servers | to_entries | all(.value.listen == [":80"])' adapted.json > /dev/null
    jq -e '[.. | .trusted_proxies? // empty] | flatten | index("192.0.2.1") != null' adapted.json > /dev/null
    touch $out
  '';
}
