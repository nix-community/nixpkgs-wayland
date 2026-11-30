# Version of a package built from an unstable revision, from its metadata.nix.
# https://github.com/NixOS/nixpkgs/blob/master/pkgs/README.md#versioning, with the rev appended:
# <last release>-unstable-<commit date>-<rev prefix>, e.g. 0.20.0-unstable-2026-11-27-b79e7f2c27f1
metadata:
"${metadata.lastRelease}-unstable-${metadata.date}-${builtins.substring 0 12 metadata.rev}"
