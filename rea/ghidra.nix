{ lib, ghidra-bin, fetchzip, fetchgit, openjdk25 }:

# Ghidra 12.2 (REA only takes 12.x from 12.2, nixpkgs has 12.0) on the Java 25 it wants, with the ARCompact
# processor module (ARC600/ARC700), which upstream hasn't merged yet: NationalSecurityAgency/ghidra#3006, at the
# head the author rebased onto 12.1.2. ARCv2 (ARC EM/HS) isn't in it. Its SLEIGH spec and Java userop library (the emulator's `norm`) are
# compiled with this Ghidra's own sleigh and jars.
#
# ghidra-arcompact-12.2.patch: the userop library on 12.2's API (@UseropLibrary(id), @PcodeUserop builders).
#
# ghidra-arcompact-loop.patch: LP/LPcc's loop end branched back through the LP_START register, an indirect jump
# the decompiler gave up on ("treating indirect jump as call"). LP now leaves the distance back to LP_START in the
# loop end's context too, so the back edge is a direct branch. Code that rewrites LP_START itself (SR) would be
# modelled wrong, compilers don't.
#
# Emulating LP/LPcc is still broken: Ghidra's emulator drops context a `globalset` puts anywhere but the current
# instruction (NationalSecurityAgency/ghidra#9337, Xtensa's loop and PIC's do too). Disassembly and decompilation
# take context from the program, not the emulator, so they're unaffected.
let
  arc = fetchgit {
    url = "https://github.com/niooss-ledger/ghidra.git";
    rev = "d3fbf109ada6d051750e973779170c1758622530";
    sparseCheckout = [ "Ghidra/Processors/ARC" ];
    hash = "sha256-14HrE22ghN6HrGy8q0Cu8p+a/DB9oebMG0v1NT3fa7g=";
  };
in
(ghidra-bin.override { openjdk21 = openjdk25; }).overrideAttrs (old: {
  version = "12.2";
  src = fetchzip {
    url = "https://github.com/NationalSecurityAgency/ghidra/releases/download/Ghidra_12.2_build/ghidra_12.2_PUBLIC_20261016.zip";
    hash = "sha256-ueJ5zUytJsXR6S3o/s/Qgp+MBWKFKsu3jhWQstTpqeI=";
  };

  nativeBuildInputs = old.nativeBuildInputs ++ [ openjdk25 ];

  # After launch.sh is wrapped with its JDK, which sleigh runs through.
  postFixup = old.postFixup + ''
    ghidra=$out/lib/ghidra
    src=$TMPDIR/arc
    cp -r ${arc} $src
    chmod -R u+w $src
    patch -p1 -d $src < ${./ghidra-arcompact-12.2.patch}
    patch -p1 -d $src < ${./ghidra-arcompact-loop.patch}

    module=$ghidra/Ghidra/Processors/ARC
    mkdir -p $module/lib
    cp -r $src/Ghidra/Processors/ARC/{Module.manifest,data} $module

    # Ghidra keeps its settings under HOME.
    export HOME=$TMPDIR
    $ghidra/support/sleigh $module/data/languages/ARCompact.slaspec
    [ -f $module/data/languages/ARCompact.sla ]

    classpath=$(find $ghidra/Ghidra/Framework $ghidra/Ghidra/Features -name '*.jar' | tr '\n' :)
    javac -d $TMPDIR/arc-classes -cp "$classpath" \
      $(find $src/Ghidra/Processors/ARC/src/main/java -name '*.java')
    jar cf $module/lib/ARC.jar -C $TMPDIR/arc-classes .
  '';

  passthru = (old.passthru or { }) // { inherit arc; };
})
