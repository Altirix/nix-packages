{ lib, buildNpmPackage, fetchurl, nodejs_24 }:

# Web search through a SearXNG instance, and a page reader (web_url_read). Built from the npm tarball (compiled
# dist/), which has no lockfile; the one from the release commit matches its dependencies.
let
  lockfile = fetchurl {
    # Release 2.13.0.
    url = "https://raw.githubusercontent.com/ihor-sokoliuk/mcp-searxng/87554701cd0c3896957d2199c4b86c73daf105b6/package-lock.json";
    hash = "sha256-zdjk0eJrLBnzbWXMyRdY1trJjFXxWIfp68cdrAu1wug=";
  };
in
buildNpmPackage (finalAttrs: {
  pname = "mcp-searxng";
  version = "2.13.0";

  src = fetchurl {
    url = "https://registry.npmjs.org/mcp-searxng/-/mcp-searxng-${finalAttrs.version}.tgz";
    hash = "sha256-NMb1wweri83HWhjYGkR9sj24t3aWibPVYoxJf7Hz+Jw=";
  };

  postPatch = ''
    cp ${lockfile} package-lock.json
  '';

  npmDepsHash = "sha256-Z7p6uEnlvADaLLmOpedujGR01VK1Pw+zqJa7P2891m0=";

  nodejs = nodejs_24;
  # Already built, and prepack would rebuild it.
  dontNpmBuild = true;
  npmPackFlags = [ "--ignore-scripts" ];
  npmFlags = [ "--ignore-scripts" ];

  meta = {
    description = "MCP server for SearXNG";
    homepage = "https://github.com/ihor-sokoliuk/mcp-searxng";
    license = lib.licenses.mit;
    mainProgram = "mcp-searxng";
  };
})
