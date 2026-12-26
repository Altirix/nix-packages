# NixOS VM test of services.finance on one host with services.balance, both behind a proxy, as nix-config runs them: each
# name reaches its own app, sign-in with a real Kanidm for its group only, an export, the limit on sign-ins for each
# client, and the backup, made nightly and before a release, put back with finance-restore. Not a flake check, as balance/vm.nix:
# nix build -L .#finance-vm-test (flake.nix).
{ self, pkgs }:
let
  # Made for this test, as is every secret here.
  certificate = pkgs.runCommand "idm-test-certificate" { nativeBuildInputs = [ pkgs.openssl ]; } ''
    mkdir $out
    openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 36500 -subj /CN=idm.test \
      -addext subjectAltName=DNS:idm.test -addext basicConstraints=critical,CA:FALSE \
      -addext extendedKeyUsage=serverAuth -keyout $out/key.pem -out $out/cert.pem
  '';
  idmAdminPassword = pkgs.writeText "idm-admin-password" "a made up password for idm_admin";
  # With characters that a client may encode and Kanidm does not decode.
  clientSecret = pkgs.writeText "client-secret" "a-made-up_client-secret-for-the-test=";
  signIn = pkgs.writeShellScriptBin "vm-sign-in" ''
    export KANIDM_URL=https://idm.test:8443 FINANCE_URL=http://finance.test FINANCE_ORIGIN=https://finance.test
    export IDM_ADMIN_PASSWORD_FILE=${idmAdminPassword} SSL_CERT_FILE=${certificate}/cert.pem
    exec ${pkgs.python3.interpreter} ${./vm-sign-in.py} "$@"
  '';
in
pkgs.testers.runNixOSTest {
  name = "finance";

  nodes.machine =
    { lib, pkgs, ... }:
    {
      imports = [
        self.nixosModules.balance
        self.nixosModules.finance
      ];

      services.balance = {
        enable = true;
        domain = "balance.test";
        https = false;
        trustedProxies = [ "127.0.0.1" ];
        trustedProxyHops = 2;
        rates.enable = false;
      };
      services.finance = {
        enable = true;
        domain = "finance.test";
        https = false;
        trustedProxies = [ "127.0.0.1" ];
        sso = {
          issuer = "https://idm.test:8443/oauth2/openid/finance";
          clientSecretFile = clientSecret;
          name = "Kanidm";
          allowedGroups = [ "finance_users@idm.test" ];
        };
        credentialsKeyFile = pkgs.writeText "key" "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=";
      };
      networking.hosts."127.0.0.1" = [ "balance.test" "finance.test" "idm.test" ];
      # The other firewall of NixOS. balance/vm.nix has the default one.
      networking.nftables.enable = true;
      # A rebuild that restarts PostgreSQL and both APIs, and loads the firewall again.
      specialisation.rebuilt.configuration = {
        networking.firewall.allowedTCPPorts = [ 8081 ];
        systemd.services = lib.genAttrs [ "postgresql" "balance-api" "finance-api" ] (_: { environment.REBUILT = "1"; });
      };
      systemd.services.finance-api.environment.NODE_EXTRA_CA_CERTS = "${certificate}/cert.pem";

      # The client as nix-config's homelab.sso.server makes it. Ana is in the app's group. Ben only has the client's
      # scopes, so the app itself has to refuse them.
      services.kanidm = {
        package = pkgs.kanidm_1_12.withSecretProvisioning;
        server = {
          enable = true;
          settings = {
            domain = "idm.test";
            origin = "https://idm.test:8443";
            bindaddress = "127.0.0.1:8443";
            tls_chain = "${certificate}/cert.pem";
            tls_key = "${certificate}/key.pem";
          };
        };
        provision = {
          enable = true;
          instanceUrl = "https://localhost:8443";
          idmAdminPasswordFile = idmAdminPassword;
          groups = {
            finance_users = { };
            others = { };
          };
          persons.ana = {
            displayName = "Ana";
            groups = [ "finance_users" ];
          };
          persons.ben = {
            displayName = "Ben";
            groups = [ "others" ];
          };
          systems.oauth2.finance = {
            displayName = "Finance";
            originUrl = "https://finance.test/v1/session/callback";
            originLanding = "https://finance.test/";
            basicSecretFile = clientSecret;
            scopeMaps.finance_users = [ "openid" "groups" ];
            scopeMaps.others = [ "openid" "groups" ];
          };
        };
      };

      environment.systemPackages = [ pkgs.curl pkgs.jq pkgs.unzip signIn ];

      # Without KVM, initdb and Node's start outlast their timeouts.
      systemd.services.postgresql.serviceConfig.TimeoutStartSec = lib.mkForce "15min";
      systemd.services.kanidm.serviceConfig.TimeoutStartSec = lib.mkForce "15min";
      systemd.services.balance-api.serviceConfig.TimeoutStartSec = lib.mkForce "15min";
      systemd.services.finance-api.serviceConfig.TimeoutStartSec = lib.mkForce "15min";
      virtualisation.memorySize = 3072;
      virtualisation.cores = 2;
    };

  testScript = builtins.readFile ./vm.py;
}
