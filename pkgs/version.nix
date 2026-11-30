# Version of a package built from an unstable revision, from its metadata.nix:
# 0-unstable-<commit date>-<rev prefix>, e.g. 0-unstable-2024-01-15-21b57eab1c6e
metadata: "0-unstable-${metadata.date}-${builtins.substring 0 12 metadata.rev}"
