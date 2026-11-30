rec {
  domain = "github.com";
  owner = "any1";
  repo = "neatvnc";
  repo_git = "https://${domain}/${owner}/${repo}";
  branch = "master";
  rev = "57cc64b3871c429800e25ed5724b1b2c7a04e134";
  date = "2026-04-26";
  lastRelease = "1.0.0";
  sha256 = "sha256-yEWNiazRxc8G7ToqOcTtCXEuBCgXO64v31Xx1YeOPCM=";
  # Until nettle 4.0+ is in nixpkgs
  skip = true;
}
