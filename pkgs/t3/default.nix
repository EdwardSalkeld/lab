{ stdenvNoCC, fetchurl }:
stdenvNoCC.mkDerivation rec {
  pname = "t3";
  version = "0.1.13";
  src = fetchurl {
    url = "https://github.com/pingdotgg/t3code/releases/download/v${version}/t3-${version}-linux-x64.tar.gz";
    hash = "sha256-ZOD4RG0/YYsVfU5aCmgIqzyL8aGz5E6rMQDlVL4F5dc=";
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
