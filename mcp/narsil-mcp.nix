{ lib, rustPlatform, fetchFromGitHub, pkg-config, openssl, zstd, git, python3 }:

# narsil-mcp, an MCP server for code intelligence: symbols, call graphs, git history and an RDF code graph with SPARQL,
# from tree-sitter (Nix, Bash and Python among its languages). Built from source with the `graph` feature, which the
# release binaries leave out. No `neural` feature: its ONNX runtime downloads binaries and models at build time.
# Bump: the tag in `rev`, then `hash` and `cargoHash` (nix-update does both).
rustPlatform.buildRustPackage (finalAttrs: {
  pname = "narsil-mcp";
  version = "1.9.0";

  src = fetchFromGitHub {
    owner = "postrv";
    repo = "narsil-mcp";
    rev = "v${finalAttrs.version}";
    hash = "sha256-sU7GoqYbjzn3VewOUuDAiUdHXBXcN29Urwq5Q7DP3pE=";
  };

  cargoHash = "sha256-+wTSKMAMjUP+QLJwpy77H0x0GL+13cM8BZTjVwr0LFs=";

  nativeBuildInputs = [ pkg-config rustPlatform.bindgenHook ];
  buildInputs = [ openssl zstd ];

  buildNoDefaultFeatures = true;
  buildFeatures = [ "native" "graph" ];

  # The library's unit tests, as upstream's flake runs them. The integration tests need git and a network.
  cargoTestFlags = [ "--lib" ];
  # The LSP tests start `git` and a Python stub server.
  nativeCheckInputs = [ git python3 ];
  # tree-sitter-haskell 0.23.1 corrupts the heap under tree-sitter 0.26 (its parser test aborts every time), so Haskell
  # files are not parsed and that test is skipped. Take this out when a release fixes it.
  checkFlags = [ "--skip=parser::tests::test_parse_haskell" ];
  postPatch = ''
    substituteInPlace src/parser.rs --replace-fail 'extensions: vec!["hs", "lhs"],' 'extensions: vec![],'
    # The stub server's `#!/usr/bin/env` does not exist in the build sandbox.
    substituteInPlace src/lsp.rs --replace-fail '#!/usr/bin/env python3' '#!${lib.getExe python3}'
  '';

  meta = {
    description = "MCP server for code intelligence: symbols, call graphs and a SPARQL code graph, fully local";
    homepage = "https://github.com/postrv/narsil-mcp";
    changelog = "https://github.com/postrv/narsil-mcp/blob/v${finalAttrs.version}/CHANGELOG.md";
    license = with lib.licenses; [ mit asl20 ];
    platforms = lib.platforms.linux;
    mainProgram = "narsil-mcp";
  };
})
