{ pkgs, ... }:

{
  # The standard interactive Python for every Lab-managed host.
  environment.systemPackages = [ pkgs.python314 ];

  # Otherwise every host installs Python's HTML manual, which is built from
  # source and fails for 3.14.11. Man pages are not affected.
  documentation.doc.enable = false;
}
