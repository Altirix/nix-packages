# NixOS VM test of services.finance on one host with services.balance, both behind a proxy, as nix-config runs them: each
# name reaches its own app, the password command, an export, the limit on failed sign-ins for each client, and the
# backup, made nightly and before a release, put back with finance-restore. Not a flake check, as balance/vm.nix:
# nix build -L .#finance-vm-test (flake.nix).
{ self, pkgs }:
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
        # Made for this test.
        credentialsKeyFile = pkgs.writeText "key" "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=";
      };
      networking.hosts."127.0.0.1" = [ "balance.test" "finance.test" ];

      environment.systemPackages = [ pkgs.curl pkgs.jq pkgs.unzip ];

      # Without KVM, initdb and Node's start outlast their timeouts.
      systemd.services.postgresql.serviceConfig.TimeoutStartSec = lib.mkForce "15min";
      systemd.services.balance-api.serviceConfig.TimeoutStartSec = lib.mkForce "15min";
      systemd.services.finance-api.serviceConfig.TimeoutStartSec = lib.mkForce "15min";
      virtualisation.memorySize = 2048;
      virtualisation.cores = 2;
    };

  testScript = builtins.readFile ./vm.py;
}
