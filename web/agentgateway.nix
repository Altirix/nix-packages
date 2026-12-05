{ lib, stdenvNoCC, fetchurl }:

# agentgateway, an MCP-aware proxy (nix-config's modules/services/web, `audit`). Upstream's release binary,
# statically linked: building it means its Rust workspace and the admin UI's npm build, for a binary that runs as is.
stdenvNoCC.mkDerivation (finalAttrs: {
  pname = "agentgateway";
  version = "1.8.1";

  src = fetchurl {
    url = "https://github.com/agentgateway/agentgateway/releases/download/v${finalAttrs.version}/agentgateway-linux-amd64";
    hash = "sha256-ae0RnXlLdy6uq4TnOEBDqFV8OzNsehmIKErWglSbsZE=";
  };

  dontUnpack = true;
  installPhase = ''
    install -Dm755 $src $out/bin/agentgateway
  '';

  meta = {
    description = "Proxy for agentic traffic: MCP, A2A and LLMs";
    homepage = "https://agentgateway.dev";
    license = lib.licenses.asl20;
    platforms = [ "x86_64-linux" ];
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
    mainProgram = "agentgateway";
  };
})
