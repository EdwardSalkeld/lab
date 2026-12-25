{ buildGo127Module, src }:

buildGo127Module {
  pname = "bbmb-server";
  version = "v21";
  inherit src;
  modRoot = "server";
  vendorHash = "sha256-rYKgzIdWdupmbag2pfHjTuJTG69ZAZWTWVLjsyYojHQ=";
  subPackages = [ "." ];
  doCheck = false;
  # Upstream bbmb requires Go 1.27.
  postInstall = ''
    mv "$out/bin/server" "$out/bin/bbmb-server"
  '';
}
