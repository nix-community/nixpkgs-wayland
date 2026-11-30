rec {
  domain = "github.com";
  owner = "any1";
  repo = "wayvnc";
  repo_git = "https://${domain}/${owner}/${repo}";
  branch = "master";
  rev = "3423d09178721b4eab8ee38d760cc5a4f2fc7d58";
  date = "2026-07-04";
  lastRelease = "0.10.0";
  sha256 = "sha256-WnbyR7dexh8kEkxjOMTxJmSz1ryF1Q4b5JyRUnw5F4g=";
  # Until neatvnc is unskipped
  skip = true;
}
