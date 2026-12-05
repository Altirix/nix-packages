{ lib, buildNpmPackage, fetchurl, nodejs_24 }:

# Web search through a SearXNG instance, and a page reader (web_url_read). Built from the npm tarball (compiled
# dist/), which has no lockfile; the one from the release commit matches its dependencies.
let
  lockfile = fetchurl {
    # Release 2.12.0.
    url = "https://raw.githubusercontent.com/ihor-sokoliuk/mcp-searxng/4b3f5c48e16803509db87d5a62da4897c0990d59/package-lock.json";
    hash = "sha256-y/IojBIQz8Jy56VeC9FNg4868JBGAw0ozMmhyIGy6jY=";
  };
in
buildNpmPackage (finalAttrs: {
  pname = "mcp-searxng";
  version = "2.12.0";

  src = fetchurl {
    url = "https://registry.npmjs.org/mcp-searxng/-/mcp-searxng-${finalAttrs.version}.tgz";
    hash = "sha256-XmEYXD0aHoI7NnvnpzbxP2O9Z9xmyF+oWLUvGkrpxxA=";
  };

  postPatch = ''
    cp ${lockfile} package-lock.json
  '';

  npmDepsHash = "sha256-9jfbQFg5I5oQoMpJ5JdpYBi8AWcmZHBxHHTUNQv8u9o=";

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
