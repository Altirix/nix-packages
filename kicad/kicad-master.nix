{ lib, kicad-unstable-small, fetchFromGitLab, callPackage, glslang, spirv-tools, spirv-cross, sqlite }:

# KiCad's development branch (what becomes KiCad 11), for its headless API server: `kicad-cli api-server` with
# OpenDocument, so a project's agents load one board after another (nix-config's
# modules/services/mcp/servers/kicad.nix). Pinned to the revision kicad-python (kicad-mcp-pro.nix) is built against,
# their API definitions have to match: bump both together. Not in nixpkgs' binary cache, this repo's CI compiles it
# (an hour or so) and pushes it to the lab's attic cache. The libraries stay nixpkgs' kicad-unstable ones. Saves in its
# own file format, which KiCad 10 doesn't open: view with a KiCad nightly.
(kicad-unstable-small.override {
  srcs = {
    kicadVersion = "2026-12-05";
    kicad = fetchFromGitLab {
      owner = "kicad/code";
      repo = "kicad";
      rev = "7062707e47727ebabd1532a4aefa0e3d46169975";
      hash = "sha256-M/ZsJOQlg4lWMKrSdsBuIWWiULA7nPxy54S2a5WkERA=";
    };
  };
  # KiCad itself (base.nix) as nixpkgs' recipe from May builds it, brought up to this revision. What its build has
  # come to need: its new rendering backend compiles shaders with Vulkan's tools, and it links SQLite. Its patches,
  # in place of nixpkgs': the stock data path one rebased (the function it patches moved), and writable.patch dropped
  # (KiCad makes copied template files writable itself now).
  callPackage = path: args:
    let built = callPackage path args; in
    if baseNameOf path == "base.nix" then
      built.overrideAttrs (old: {
        patches = [ ./kicad-master-stock-data-path.patch ];
        nativeBuildInputs = old.nativeBuildInputs ++ [ glslang spirv-tools spirv-cross ];
        buildInputs = old.buildInputs ++ [ sqlite ];
      })
    else built;
}).overrideAttrs (old: {
  # The wrapper, for what this revision still installs: bitmap2component and the IDF tools are gone.
  installPhase = lib.concatLines (lib.filter
    (line: !lib.any (tool: lib.hasInfix "/bin/${tool} " line) [ "bitmap2component" "dxf2idf" "idf2vrml" "idfcyl" "idfrect" ])
    (lib.splitString "\n" old.installPhase));
})
