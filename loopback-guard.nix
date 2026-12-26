# Lets only `users` open connections to a TCP port of this host's loopback addresses. An app that listens there for its
# proxy is otherwise open to every process of the host: a broken neighbour could reach it past the proxy, and write any
# client address in X-Forwarded-For. Imported by balance/module.nix and finance/module.nix. It covers both firewall
# backends of NixOS, and does nothing with networking.firewall.enable = false.
{ config, lib }:
{ name, port, users }:
let
  nft = config.networking.nftables.enable;
  jump = "OUTPUT -o lo -p tcp --syn --dport ${toString port} -j ${name}";
  removeJump = "ip46tables -D ${jump} 2>/dev/null || true";
in
lib.mkIf config.networking.firewall.enable {
  firewall = lib.mkIf (!nft) {
    # Loaded again on each change, so it first takes its old rules away.
    extraCommands = ''
      ${removeJump}
      ip46tables -N ${name} 2>/dev/null || true
      ip46tables -F ${name}
      ${lib.concatMapStrings (user: ''
        ip46tables -A ${name} -m owner --uid-owner ${user} -j RETURN
      '') users}
      ip46tables -A ${name} -p tcp -j REJECT --reject-with tcp-reset
      ip46tables -A ${jump}
    '';
    extraStopCommands = ''
      ${removeJump}
      ip46tables -F ${name} 2>/dev/null || true
      ip46tables -X ${name} 2>/dev/null || true
    '';
  };

  nftables = lib.mkIf nft {
    tables.${name} = {
      family = "inet";
      content = ''
        chain output {
          type filter hook output priority filter; policy accept;
          oifname "lo" tcp dport ${toString port} tcp flags & (fin | syn | rst | ack) == syn meta skuid != { ${lib.concatMapStringsSep ", " (user: ''"${user}"'') users} } reject with tcp reset
        }
      '';
    };
    # The build checks the rules where these users do not exist.
    preCheckRuleset = ''
      sed -i -E '/tcp dport ${toString port} /s/skuid != \{[^}]*\}/skuid != 0/' ruleset.conf
    '';
  };
}
