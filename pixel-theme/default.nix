{ lib, stdenvNoCC, python3, nodejs, switchboard }:

# The pixel look that the lab's pages share: backgrounds and crabs, drawn here by draw.py, a script that makes a
# background react to the pointer, the style of Kanidm's sign-in page and of Homepage, and the nginx configuration that
# picks a random picture. See README.md. The font is Switchboard's own (flake input), under the OFL.
stdenvNoCC.mkDerivation {
  pname = "pixel-theme";
  version = "1.0.0";

  src = lib.fileset.toSource {
    root = ./.;
    fileset = lib.fileset.unions [ ./draw.py ./theme.json ./background.js ./kanidm.css ./kanidm.conf ./homepage.css ./homepage.js ];
  };

  nativeBuildInputs = [ (python3.withPackages (p: [ p.numpy p.pillow ])) ];

  buildPhase = ''
    runHook preBuild
    mkdir look
    python3 draw.py look "$out/share/pixel-theme"
    runHook postBuild
  '';

  installPhase = ''
    runHook preInstall
    mkdir -p "$out/share"
    mv look/nginx "$out/nginx"
    mv look "$out/share/pixel-theme"
    cp kanidm.conf "$out/nginx/"
    cp background.js kanidm.css homepage.css homepage.js "$out/share/pixel-theme/"
    install -Dm644 -t "$out/share/pixel-theme/fonts" ${switchboard}/internal/portal/static/fonts/pragmasevka-*
    runHook postInstall
  '';

  doInstallCheck = true;
  nativeInstallCheckInputs = [ nodejs ];
  # Every address in the styles is a file here, but for the random ones, which nginx serves.
  installCheckPhase = ''
    runHook preInstallCheck
    cd "$out/share/pixel-theme"
    node --check background.js
    node --check homepage.js
    for path in $(grep -oh '/look/[^")]*' ./*.css background/*.css | sort -u); do
      case "$path" in
        /look/random/*) grep -qF "location = $path " "$out/nginx/server.conf" ;;
        *) test -f ".''${path#/look}" ;;
      esac || { echo "$path is in a stylesheet, but not in the theme"; exit 1; }
    done
    runHook postInstallCheck
  '';

  meta = {
    description = "Pixel backgrounds and crabs for the lab's web pages, a random one each visit";
    license = lib.licenses.mit;
    platforms = lib.platforms.all;
  };
}
