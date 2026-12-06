{ lib, stdenv, callPackage, fetchurl, makeWrapper, autoPatchelfHook, python3, nodejs, openjdk25, staticOnly ? false }:

# REA (rea-agents) from the npm tarball: it ships the compiled dist/ and bundles every dependency
# (bundleDependencies), so it's unpacked as is, no npm install. Frida, the one optional dependency, isn't in it
# and REA runs without it. REA checks the Ghidra and JADX versions it gets, passthru has the ones this release takes.
stdenv.mkDerivation (finalAttrs: {
  pname = "rea-agents";
  version = "7.0.0";

  src = fetchurl {
    url = "https://registry.npmjs.org/rea-agents/-/rea-agents-${finalAttrs.version}.tgz";
    hash = "sha256-pBYmHbMRbFwrjGaWVi0SR3r9dtwP8z+3WlpGKENV1eo=";
  };

  nativeBuildInputs = [ makeWrapper python3 ] ++ lib.optionals (!staticOnly) [ autoPatchelfHook ];
  # node-pty's prebuilt pty.node.
  buildInputs = lib.optionals (!staticOnly) [ stdenv.cc.cc.lib ];

  dontConfigure = true;
  dontBuild = true;

  installPhase = ''
    runHook preInstall

    pkg=$out/lib/node_modules/rea-agents
    mkdir -p $pkg $out/bin
    cp -r . $pkg

    # Prebuilt binaries for every other platform.
    rm -r $pkg/native/windows $pkg/node_modules/@lydell/node-pty-{darwin-*,win32-*,linux-arm64}

    for bin in rea rea-agents; do
      makeWrapper ${lib.getExe nodejs} $out/bin/$bin --add-flags $pkg/scripts/rea.mjs
    done

    runHook postInstall
  '';

  # staticOnly drops the modules behind the tools that run a program the caller names:
  # node-pty (capture_process_scenario) and playwright-core (browser and Electron launch).
  # Those tools stay listed and fail, everything else is untouched.
  #
  # The bundled MCP SDK also speaks protocol 2026-07-28, whose requests are stateless: supergateway then gives a
  # client that discovers first no session, and the target it opened is gone by its next call. Without it,
  # clients fall back to 2025-era sessions.
  postInstall = ''
    sdk=$pkg/node_modules/@modelcontextprotocol
    grep -rlZ --include='*.js' --include='*.mjs' --include='*.cjs' 'SUPPORTED_MODERN_PROTOCOL_VERSIONS = \[FIRST_MODERN_PROTOCOL_VERSION\]' $sdk \
      | xargs -0 -r sed -i 's/SUPPORTED_MODERN_PROTOCOL_VERSIONS = \[FIRST_MODERN_PROTOCOL_VERSION\]/SUPPORTED_MODERN_PROTOCOL_VERSIONS = []/'
    if grep -rq --include='*.js' --include='*.mjs' --include='*.cjs' 'SUPPORTED_MODERN_PROTOCOL_VERSIONS = \[FIRST' $sdk; then
      echo "rea: the SDK still speaks 2026-07-28" >&2; exit 1
    fi
    grep -rq --include='*.js' --include='*.mjs' --include='*.cjs' 'SUPPORTED_MODERN_PROTOCOL_VERSIONS = \[\]' $sdk

    # Every result's text, what the model reads, also carried ~2KB of the same boilerplate: analysis_profile (the
    # provider's configuration, echoed), limitations (the tool's standing caveats) and a normalized_result that
    # only repeats raw_result (rizin's and objdump's output, twice). The text leaves without them;
    # structuredContent (the SDK validates it against REA's contract) and REA's evidence store, which bundles are
    # exported from, keep them. The call is in the server's source and in a bundled chunk whose name is a hash.
    # Both of successResult's encodings, the result's and each smaller alternative it tries when over budget.
    trim='((trim) => trim(trim, VALUE))((trim, v) => Array.isArray(v) ? v.map((x) => trim(trim, x)) : v !== null && typeof v === "object" ? Object.fromEntries(Object.entries(v).filter(([k, x]) => k !== "analysis_profile" && k !== "limitations" && !(k === "normalized_result" && JSON.stringify(x) === JSON.stringify(v.raw_result))).map(([k, x]) => [k, trim(trim, x)])) : v)'
    for value in value candidate; do
      call="encodeToolResult($value, budgetBytes, \"structured-and-text\", contract.returnsTargetContent)"
      files=$(grep -rlF "$call" $pkg/dist/server $pkg/dist/mcp || true)
      [ "$(echo "$files" | grep -c .)" -eq 2 ] || { echo "rea: expected '$call' in 2 files: $files" >&2; exit 1; }
      for f in $files; do
        substituteInPlace $f --replace-fail "$call" \
          "encodeToolResult(''${trim//VALUE/$value}, budgetBytes, \"structured-and-text\", contract.returnsTargetContent)"
      done
    done

    # ARCompact as a family of its own, which only Ghidra takes (rea-arc.py, ghidra.nix).
    python3 ${./rea-arc.py} $pkg/dist

    # The Ghidra and jadx-headless-mcp passthru hands over are the ones this release pins: a release that moves
    # either fails here, not when REA refuses them at runtime.
    grep -qF 'SUPPORTED_GHIDRA_VERSION = "${finalAttrs.passthru.ghidra.version}"' $pkg/dist/ghidra/GhidraReleasePolicy.js \
      || { echo "rea: this release doesn't take Ghidra ${finalAttrs.passthru.ghidra.version} (ghidra.nix)" >&2; exit 1; }
    grep -qF 'url: "${finalAttrs.passthru.jadxMcp.url}"' $pkg/dist/android/JadxRelease.js \
      || { echo "rea: this release pins another jadx-headless-mcp than passthru.jadxMcp" >&2; exit 1; }
  '' + lib.optionalString staticOnly ''
    rm -r $pkg/node_modules/{@lydell,playwright-core}
  '';

  passthru = {
    # The Ghidra this release takes, with ARCompact (ghidra.nix).
    ghidra = callPackage ./ghidra.nix { };

    # The jadx-headless-mcp release REA pins, by its sha256.
    jadxMcp = fetchurl {
      url = "https://github.com/1013503897/jadx-headless-mcp/releases/download/v0.8.0/jadx-headless-mcp-0.8.0-all.jar";
      hash = "sha256-S5oBwjhFwSPCF4QBgtK18sJqfKIN7D0IgQsxD8gKI3I=";
    };

    # Both need a full JDK (javac), Ghidra 12.2 wants 25.
    jdk = openjdk25;
  };

  meta = {
    description = "Reverse engineer anything, CLI and MCP server";
    homepage = "https://github.com/morluto/rea";
    license = lib.licenses.mit;
    mainProgram = "rea";
  };
})
