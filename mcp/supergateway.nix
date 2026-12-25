{ lib, buildNpmPackage, fetchurl, nodejs }:

# Supergateway, stdio MCP servers over Streamable HTTP. Built from the npm tarball (compiled dist/), the
# tarball has no lockfile, the one from the release commit matches it.
let
  lockfile = fetchurl {
    # Release 4.5.0.
    url = "https://raw.githubusercontent.com/supercorp-ai/supergateway/255a749e29bceaccbc2cd35b59604edeead3e386/package-lock.json";
    hash = "sha256-H82Gjy2EC0c/m9fk1PdveeC1+mC9xpkPUtxHxfLBKtU=";
  };
in
buildNpmPackage (finalAttrs: {
  pname = "supergateway";
  version = "4.5.0";

  src = fetchurl {
    url = "https://registry.npmjs.org/supergateway/-/supergateway-${finalAttrs.version}.tgz";
    hash = "sha256-P5NB0+NlKzz75HEj57VMyHvfFtepiJ/H6sfB4WDf+CE=";
  };

  postPatch = ''
    cp ${lockfile} package-lock.json
  '';

  npmDepsHash = "sha256-l3E7HpFxdESWT6oZtwNIikXbaXYCDmzLQKjgit8pK7Y=";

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
