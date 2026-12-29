{ stdenvNoCC, fetchurl }:
stdenvNoCC.mkDerivation rec {
  pname = "t3";
  version = "0.1.17";
  src = fetchurl {
    url = "https://github.com/pingdotgg/t3code/releases/download/v${version}/t3-${version}-linux-x64.tar.gz";
    hash = "sha256-v09ftCfMxE2YD2eIQlL+vI809ZAqwHc0wcrCsrM/My4=";
  };
  # Preserve the embedded runtime and its adjacent client and native modules.
  dontFixup = true;
  installPhase = ''
    mkdir -p "$out/bin" "$out/libexec/t3"
    cp -R . "$out/libexec/t3/"
    ln -s "$out/libexec/t3/t3" "$out/bin/t3"
  '';
  meta.platforms = [ "x86_64-linux" ];
}
