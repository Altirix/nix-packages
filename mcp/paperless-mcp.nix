{ lib, buildNpmPackage, fetchurl, nodejs_24 }:

# Paperless-NGX over MCP: documents, tags, correspondents, document types, custom fields. Built from the npm
# tarball (compiled build/), which has no lockfile; the one from the release commit matches its dependencies.
let
  lockfile = fetchurl {
    # Release 2.3.1.
    url = "https://raw.githubusercontent.com/baruchiro/paperless-mcp/11e31312bcae61500e95f719eac00d4068d4a97c/package-lock.json";
    hash = "sha256-g+NkxYAPSnOJP/aK9opx9+6Wn2y7PdHmU7x2AWWDWXo=";
  };
in
buildNpmPackage (finalAttrs: {
  pname = "paperless-mcp";
  version = "2.3.1";

  src = fetchurl {
    url = "https://registry.npmjs.org/@baruchiro/paperless-mcp/-/paperless-mcp-${finalAttrs.version}.tgz";
    hash = "sha256-AjGwxm2o/WfU6Wa0CeplJxYaMrzZzN/gS8Ed9D5MdQU=";
  };

  # Its axios calls have no timeout: with Paperless busy (OCR) a call never returns and the client sees the server
  # hang. PAPERLESS_MCP_TIMEOUT_MS (default 2 min) makes them fail instead.
  patches = [ ./paperless-mcp-timeout.patch ];

  postPatch = ''
    cp ${lockfile} package-lock.json
  '';

  npmDepsHash = "sha256-dwxhJEvh4q5zMT+oerrXPu7jicOTwzKyWUhrsJyVi9g=";

  nodejs = nodejs_24;
  # Already built, and prepack would rebuild it.
  dontNpmBuild = true;
  npmPackFlags = [ "--ignore-scripts" ];
  npmFlags = [ "--ignore-scripts" ];

  meta = {
    description = "MCP server for Paperless-NGX";
    homepage = "https://github.com/baruchiro/paperless-mcp";
    license = lib.licenses.isc;
    mainProgram = "paperless-mcp";
  };
})
