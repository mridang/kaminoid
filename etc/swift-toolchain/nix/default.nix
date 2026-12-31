# The slim Swift toolchain as Nix packages. It repackages the official release tarball with the same build.sh
# that makes the .deb, .rpm and Arch packages; the version and the sha256 of each tarball come from ../versions.json.
#
#   nix-build nix -A toolchain                 # build, test, format, publish
#   nix-build nix -A toolchainWithDocs         # adds DocC
#   nix-build nix -A toolchainWithClang        # adds the real clang for C and C++ dependencies
#   nix-build nix -A format                    # swift-format only
#
# Linux only (x86_64 and aarch64): the official Linux tarballs do not run on macOS.
{ pkgs ? import <nixpkgs> { } }:
let
  inherit (pkgs) lib stdenv;
  versions = builtins.fromJSON (builtins.readFile ../versions.json);
  arch = {
    x86_64-linux = "x86_64";
    aarch64-linux = "aarch64";
  }.${stdenv.hostPlatform.system} or (throw "swift-slim supports x86_64-linux and aarch64-linux, not ${stdenv.hostPlatform.system}");
  tarball = versions.tarballs.ubuntu2204.${arch};

  src = pkgs.fetchurl {
    inherit (tarball) url sha256;
    name = "swift-${versions.version}-ubuntu2204-${arch}.tar.gz";
  };

  # build.sh and the shim, copied into the store so that the build does not depend on the checkout
  scripts = pkgs.runCommandLocal "swift-slim-scripts" { } ''
    mkdir -p $out
    cp ${../build.sh} $out/build.sh
    cp ${../clang-shim} $out/clang-shim
    chmod +x $out/build.sh $out/clang-shim
  '';

  mk = { pname, profile, docs ? false, description }: stdenv.mkDerivation {
    inherit pname src;
    version = versions.version;
    dontUnpack = true;

    nativeBuildInputs = [ pkgs.autoPatchelfHook pkgs.makeWrapper pkgs.gnutar pkgs.gzip pkgs.findutils pkgs.gnugrep pkgs.gawk pkgs.gnused pkgs.coreutils ];
    # What the official binaries load from the system on a regular Linux: the same libraries that the deb and rpm packages depend on.
    buildInputs = [ stdenv.cc.cc.lib pkgs.zlib pkgs.curl pkgs.libxml2 pkgs.sqlite pkgs.ncurses pkgs.util-linux.lib ];

    # build.sh strips the binaries and removes their unwind tables itself; Nix must not touch them again.
    dontStrip = true;
    dontFixup = false;

    buildPhase = ''
      runHook preBuild
      ${pkgs.bash}/bin/bash ${scripts}/build.sh --profile ${profile} --lean ${lib.optionalString docs "--with-docs"} \
        --distro ubuntu2204 --arch ${arch} --version ${versions.version} --tarball $src --out $PWD/tree
      runHook postBuild
    '';

    installPhase = ''
      runHook preInstall
      # Keep the official <root>/usr layout (SwiftPM from Swift 6.3 finds its libraries by it) and link the tools into bin/.
      mkdir -p $out/bin
      cp -a tree/usr $out/usr
      for t in ${if profile == "format" then "swift-format" else "swift swiftc swift-build swift-test swift-run swift-package swift-format"}${lib.optionalString docs " docc"}; do
        ln -s ../usr/bin/$t $out/bin/$t
      done
      runHook postInstall
    '';

    # The compiler shim and SwiftPM look for gcc, binutils and git on PATH; give them the Nix ones.
    postFixup = lib.optionalString (profile != "format") ''
      for t in swift-package swift-driver; do
        wrapProgram $out/usr/bin/$t \
          --prefix PATH : ${lib.makeBinPath [ stdenv.cc pkgs.binutils pkgs.git ]} \
          --set-default SWIFT_SLIM_CC ${stdenv.cc}/bin/gcc \
          --set-default SWIFT_SLIM_CXX ${stdenv.cc}/bin/g++
      done
    '';

    meta = {
      inherit description;
      homepage = "https://www.swift.org";
      license = lib.licenses.asl20;
      platforms = [ "x86_64-linux" "aarch64-linux" ];
      sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
      mainProgram = if profile == "format" then "swift-format" else "swift";
    };
  };
in
{
  format = mk { pname = "swift-slim-format"; profile = "format"; description = "swift-format from the official Swift release"; };
  toolchain = mk { pname = "swift-slim"; profile = "core"; description = "Pruned official Swift toolchain: build, test, format, publish"; };
  toolchainWithDocs = mk { pname = "swift-slim-docs"; profile = "core"; docs = true; description = "Pruned official Swift toolchain with DocC"; };
  toolchainWithClang = mk { pname = "swift-slim-clang"; profile = "full"; docs = true; description = "Pruned official Swift toolchain with DocC and the real clang"; };
}
