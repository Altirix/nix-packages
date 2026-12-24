{ lib, buildGoModule, fetchFromGitHub, go }:

# VictoriaLogs over MCP, VictoriaMetrics' own server: LogsQL queries, streams, fields, hits and stats, and a search of
# the VictoriaLogs docs, which are built in. Its tools only read. Bump: version and hash.
buildGoModule (finalAttrs: {
  pname = "mcp-victorialogs";
  version = "1.12.0";

  src = fetchFromGitHub {
    owner = "VictoriaMetrics";
    repo = "mcp-victorialogs";
    tag = "v${finalAttrs.version}";
    hash = "sha256-CltSsLFTeZWKcNsJwQ9w881Om3/tlHF0KoGwVOmakMs=";
  };

  # Its dependencies are in the repo (vendor/).
  vendorHash = null;

  # go.mod asks for Go's newest patch release, often ahead of nixpkgs'. The one here builds it.
  postPatch = ''
    sed -i 's/^go .*/go ${go.version}/' go.mod
  '';

  subPackages = [ "cmd/mcp-victorialogs" ];

  ldflags = [ "-s" "-w" "-X main.version=${finalAttrs.version}" ];

  meta = {
    description = "MCP server for VictoriaLogs";
    homepage = "https://github.com/VictoriaMetrics/mcp-victorialogs";
    license = lib.licenses.asl20;
    mainProgram = "mcp-victorialogs";
  };
})
