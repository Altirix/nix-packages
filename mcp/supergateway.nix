{ lib, buildNpmPackage, fetchurl, nodejs }:

# Supergateway, stdio MCP servers over Streamable HTTP. Built from the npm tarball (compiled dist/), the
# tarball has no lockfile, the one from the release commit matches it.
let
  lockfile = fetchurl {
    # Release 4.4.0.
    url = "https://raw.githubusercontent.com/supercorp-ai/supergateway/008056e397e66482ce78b1fb9343171601fcd96a/package-lock.json";
    hash = "sha256-p2bVYmw4WDUxW9hav8fyFWbppRyZ5A7FEhk3EyguzSw=";
  };
in
buildNpmPackage (finalAttrs: {
  pname = "supergateway";
  version = "4.4.0";

  src = fetchurl {
    url = "https://registry.npmjs.org/supergateway/-/supergateway-${finalAttrs.version}.tgz";
    hash = "sha256-XJUdzKJg/fjOdenoDeCHCv3ZzmVoi/IjM6tDJlLqfZY=";
  };

  postPatch = ''
    cp ${lockfile} package-lock.json
  '';

  npmDepsHash = "sha256-c+QJG2XQt0StkoDRg3OMjgm4QZ39dSadodQn8u5qQ0w=";

  inherit nodejs;
  # Already built, and prepack would rebuild it.
  dontNpmBuild = true;
  npmPackFlags = [ "--ignore-scripts" ];
  npmFlags = [ "--ignore-scripts" ];

  meta = {
    description = "Run MCP stdio servers over SSE, WebSockets or Streamable HTTP";
    homepage = "https://github.com/supercorp-ai/supergateway";
    license = lib.licenses.mit;
    mainProgram = "supergateway";
  };
})
