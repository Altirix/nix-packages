{ lib, stdenv, nodejs_22, nodejs-slim_22, pnpm_10, pnpmConfigHook, makeWrapper, src, version, pnpmDeps }:

# The Finance API, from the pnpm workspace of Altirix/finance (apps/api, packages/core). Built as balance-server is
# (balance/server.nix): no JavaScript build, the TypeScript source runs on Node through tsx, and node_modules keeps only
# what that needs. share/finance has upstream's Caddy rules, for module.nix.
stdenv.mkDerivation {
  pname = "finance-server";
  inherit version src pnpmDeps;

  nativeBuildInputs = [ nodejs_22 pnpm_10 pnpmConfigHook makeWrapper ];
  buildInputs = [ nodejs-slim_22 ];

  pnpmWorkspaces = [ "@finance/api..." ];

  dontBuild = true;

  installPhase = ''
    runHook preInstall

    app=$out/lib/finance
    mkdir -p $app/apps $app/packages $out/bin
    cp -r package.json pnpm-workspace.yaml tsconfig.base.json node_modules $app/
    cp -r packages/core $app/packages/
    cp -r apps/api $app/apps/
    install -Dm444 -t $out/share/finance config/finance.caddy

    (
      cd $app
      source ${../balance/prune-node-modules.sh}
      prune_node_modules apps/api packages/core
    )
    # pnpmConfigHook pointed the shebangs at the build's nodejs; point them at the runtime.
    patchShebangs --update --host $app/node_modules

    wrap() {
      makeWrapper ${lib.getExe nodejs-slim_22} "$out/bin/$1" \
        --chdir "$app/apps/api" \
        --set-default NODE_ENV production \
        --add-flags "--import tsx $2"
    }
    wrap finance-api src/main.ts
    wrap finance-set-password src/auth/set-password.ts

    runHook postInstall
  '';

  meta = {
    description = "One person's investments over time: the API";
    homepage = "https://github.com/Altirix/Finance";
    license = import ./license.nix;
    platforms = lib.platforms.linux;
    mainProgram = "finance-api";
  };
}
