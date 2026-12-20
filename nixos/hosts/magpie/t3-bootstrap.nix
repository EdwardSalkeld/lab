{ pkgs, ... }:
let
  bootstrap = pkgs.writeShellApplication {
    name = "t3-bootstrap";
    runtimeInputs = with pkgs; [
      util-linux
      coreutils
      diffutils
      gawk
      e2fsprogs
      systemd
      curl
      jq
    ];
    text = builtins.readFile ./t3-bootstrap.sh;
  };
in
{
  users.users.root.openssh.authorizedKeys.keys = [
    ''restrict,expiry-time="20261222235959Z",command="${bootstrap}/bin/t3-bootstrap" ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIEQKoxobjkCpdBeI2E+d53St+flq/3q8rcSH6Ns1zlny magpie-t3-bootstrap''
  ];
}
