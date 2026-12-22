{ lib, stdenvNoCC, nodejs_22, pnpm_10, pnpmConfigHook, src, version, pnpmDeps }:

# The Finance web app (apps/web): static files, ready for a file server.
stdenvNoCC.mkDerivation {
  pname = "finance-web";
  inherit version src pnpmDeps;

  nativeBuildInputs = [ nodejs_22 pnpm_10 pnpmConfigHook ];

  pnpmWorkspaces = [ "@finance/web..." ];

  buildPhase = ''
    runHook preBuild
    pnpm --filter=@finance/web build
    runHook postBuild
  '';

  installPhase = ''
    runHook preInstall
    cp -r apps/web/dist $out
    runHook postInstall
  '';

  meta = {
    description = "One person's investments over time: the web app's static files";
    homepage = "https://github.com/Altirix/Finance";
    license = import ./license.nix;
    platforms = lib.platforms.all;
  };
}
