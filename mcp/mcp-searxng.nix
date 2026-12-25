{ lib, buildNpmPackage, fetchurl, nodejs_24 }:

# Web search through a SearXNG instance, and a page reader (web_url_read). Built from the npm tarball (compiled
# dist/), which has no lockfile; the one from the release commit matches its dependencies.
let
  lockfile = fetchurl {
    # Release 2.14.0.
    url = "https://raw.githubusercontent.com/ihor-sokoliuk/mcp-searxng/b030119613a573bacd9e2c08884fa5cad99dc49c/package-lock.json";
    hash = "sha256-2KExTkDLcW5+VOXsANS5fVzURrM0FcsfkJufBdsTda8=";
  };
in
buildNpmPackage (finalAttrs: {
  pname = "mcp-searxng";
  version = "2.14.0";

  src = fetchurl {
    url = "https://registry.npmjs.org/mcp-searxng/-/mcp-searxng-${finalAttrs.version}.tgz";
    hash = "sha256-V0S5A0sSuf9rU9t0PVN4lIRsCByOG3IZ0DhN5sw983U=";
  };

  postPatch = ''
    cp ${lockfile} package-lock.json
  '';

  npmDepsHash = "sha256-ROL1vr/4+duXW1IGOM9/OSlv+gdFIMlaVBhDkwNnuIU=";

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
