#!/usr/bin/env nu

let system = "x86_64-linux";
let forceCheck = false; # use for development to re-update all pkgs

$env.CACHIX_CACHE = (
  if "CACHIX_CACHE" in $env { $env.CACHIX_CACHE }
  else "nixpkgs-wayland"
)

$env.CACHIX_SIGNING_KEY = (
  if "CACHIX_SIGNING_KEY_NIXPKGS_WAYLAND" in $env { $env.CACHIX_SIGNING_KEY_NIXPKGS_WAYLAND }
  else "null"
)

def getBadHash [ packageName: string ] {
  let attr = (
    if "NIXPKGS_WAYLAND_BUILD_SYSTEM" in $env { $".#packages.($env.NIXPKGS_WAYLAND_BUILD_SYSTEM).($packageName)" }
    else $".#($packageName)"
  )
  print -e $"check: ($attr)"
  let val = ((do -i { ^nix build --no-link $attr }| complete)
      | get stderr)
  # print -e $"val: ($val)"

  mut val_hash = $val
  try {
    $val_hash = ($val
        | split row "\n"
        | where ($it | str contains "got:")
        | str replace --regex '\s+got:(.*)(sha256-.*)' '$2'
        | get 0
    )
  } catch {
    print -e $"FAILED TO BUILD ($packageName): stderr:"
    print -e $val
    exit -1
  }
  $val_hash
}

def replaceHash [ packageName: string, position: string, hashName: string, oldHash: string ] {
  let fakeSha256 = "0000000000000000000000000000000000000000000000000000";

  do -c { ^sd -s $"($oldHash)" $"($fakeSha256)" $"($position)" }
  let newHash = (getBadHash $packageName)
  do -c { ^sd -s $"($fakeSha256)" $"($newHash)" $"($position)" }

  print -e {packageName: $packageName, hashName: $hashName, oldHash: $oldHash, newHash: $newHash}
}

# Commit date (YYYY-MM-DD) of `rev` and the last release preceding it (its nearest
# ancestor tag, minus `tagPrefix` or a leading "v"; "0" when there is no usable one),
# used in the package version, see pkgs/version.nix
def getRevInfo [verinfo: record, rev: string] {
  let tmp = (^mktemp -d | str trim)
  let info = (
    if ("repo_git" in ($verinfo | columns)) {
      ^git -C $tmp init --quiet
      ^git -C $tmp fetch --quiet --filter=tree:0 --tags $verinfo.repo_git $rev
      {
        # not `git show`, which reads the tree and so lazily fetches it from the remote
        date: (^git -C $tmp log -1 --format=%cs FETCH_HEAD)
        tag: (do -i { ^git -C $tmp describe --tags --abbrev=0 FETCH_HEAD } | complete | get stdout)
      }
    } else {
      ^hg clone --quiet --noupdate --rev $rev $verinfo.repo_hg $"($tmp)/repo"
      {
        date: (^hg log --repository $"($tmp)/repo" --rev $rev --template '{date|shortdate}')
        tag: (^hg log --repository $"($tmp)/repo" --rev $rev --template '{latesttag}')
      }
    }
  )
  rm -rf $tmp

  let prefix = ($verinfo.tagPrefix? | default "")
  mut tag = ($info.tag | str trim | split row ":" | first)
  if ($prefix != "" and ($tag | str starts-with $prefix)) {
    $tag = ($tag | str substring ($prefix | str length)..)
  }
  $tag = ($tag | str replace --regex '^v(\d)' '$1')
  {
    date: ($info.date | str trim)
    lastRelease: (if ($tag =~ '^\d') { $tag } else { "0" })
  }
}

def updatePkg [packageName: string] {
  let position = $"pkgs/($packageName)/metadata.nix"
  let verinfo = (^nix eval --json -f $position | str trim | from json)

  let skip = (("skip" in ($verinfo | transpose | get column0)) and $verinfo.skip)
  if $skip {
    print -e $"(ansi light_yellow) update ($packageName) - (ansi light_cyan_underline)skipped(ansi reset)"
  } else {
    # Try update rev
    let newrev = (
      if ("repo_git" in ($verinfo | transpose | get column0)) {
        (do -c {
          ^git ls-remote $verinfo.repo_git $"refs/heads/($verinfo.branch)"
        } | complete | get stdout | str trim | str replace --regex '(\s+)(.*)$' "")
      } else if ( "repo_hg" in ($verinfo | transpose | get column0) ) {
        (do -c {
          ^hg identify $verinfo.repo_hg -r $verinfo.branch
        } | complete | get stdout | str trim)
      } else {
        error make { msg: "unknown repo type" }
      }
    )

    let shouldUpdate = (if ($forceCheck) {
      print -e $"(ansi light_yellow) update ($packageName) - (ansi light_yellow_underline)forced(ansi reset)"
      true
    } else if ($newrev != $verinfo.rev) {
      print -e $"(ansi light_yellow) update ($packageName) - (ansi light_yellow_underline)update to ($newrev)(ansi reset)"
      true
    } else {
      print -e $"(ansi dark_gray) update ($packageName) - noop(ansi reset)"
      false
    })

    if ($shouldUpdate) {
      let info = (getRevInfo $verinfo $newrev)
      do -c { ^sd -s $"($verinfo.rev)" $"($newrev)" $"($position)" }
      do -c { ^sd -s $'date = "($verinfo.date)";' $'date = "($info.date)";' $"($position)" }
      do -c { ^sd -s $'lastRelease = "($verinfo.lastRelease)";' $'lastRelease = "($info.lastRelease)";' $"($position)" }
      print -e {
        packageName: $packageName
        oldrev: $verinfo.rev, newrev: $newrev
        olddate: $verinfo.date, newdate: $info.date
        oldLastRelease: $verinfo.lastRelease, newLastRelease: $info.lastRelease
      }

      replaceHash $packageName $position "sha256" $verinfo.sha256
      if "vendorSha256" in ($verinfo | transpose | get column0) {
        replaceHash $packageName $position "vendorSha256" $verinfo.vendorSha256
      }

      do -c {
        ^git commit $position -m $"auto-update: ($packageName): ($verinfo.rev) => ($newrev)"
      } | complete
    }

    null
  } # end !skip
}

# Fill in `date` and `lastRelease` for the current rev of each package whose
# metadata.nix lacks them, e.g. a newly added package
def "main backfill" [] {
  let positions = (
    ls pkgs/*/metadata.nix | get name
    | where { |p| ($p | path dirname | path type) != "symlink" }
  )
  mut failed = []
  for position in $positions {
    let verinfo = (^nix eval --json -f $position | str trim | from json)
    let missing = (["date" "lastRelease"] | where { |f| $f not-in ($verinfo | columns) })
    if ($missing | is-empty) { continue }

    let info = (try { getRevInfo $verinfo $verinfo.rev } catch { null })
    if $info == null {
      print -e $"(ansi light_red) backfill ($position) - failed, rerun to retry(ansi reset)"
      $failed = ($failed | append $position)
      continue
    }
    if "date" in $missing {
      do -c { ^sd -s $'rev = "($verinfo.rev)";' $"rev = \"($verinfo.rev)\";\n  date = \"($info.date)\";" $position }
    }
    if "lastRelease" in $missing {
      do -c { ^sd -s $'date = "($info.date)";' $"date = \"($info.date)\";\n  lastRelease = \"($info.lastRelease)\";" $position }
    }
    print -e {position: $position, rev: $verinfo.rev, date: $info.date, lastRelease: $info.lastRelease}
  }
  if ($failed | is-not-empty) {
    error make { msg: $"backfill failed for: ($failed | str join ', ')" }
  }
}

def updatePkgs [] {
  let pkgs = (^nix eval --json $".#packages.($system)" --apply 'x: builtins.attrNames x' | str trim | from json)
  let pkgs = ($pkgs | where ($it != "default"))
  for pkg in $pkgs {
    updatePkg $pkg
  }
}

def "main rereadme" [] {
  let color = "yellow"
  let packageNames = (nix eval --json $".#packages.($system)" --apply 'x: builtins.attrNames x' | str trim | from json)
  let pkgList = ($packageNames | where ($it != "default"))
  let delimStart = "<!--pkgs-start-->"
  let delimEnd = "<!--pkgs-end-->"
  let pkgrows = ($pkgList | each { |packageName|
    let meta = (do -c {
      nix eval --json $".#packages.($system).($packageName).meta" | str trim | from json
    })
    let home = (if "homepage" in ($meta | transpose | get column0) {
      $meta.homepage
    } else { "__missing__" })
    ($"| [($packageName)]\(($home)\) | ($meta.description) |")
  })
  let rows = [
    $delimStart
    "| Package | Description |"
    "| --- | --- |"
    $pkgrows
    $delimEnd
  ]
  let tableText = ($rows | flatten | str join "\n")

  let regexString = ([ '(?s)(.*)' $delimStart '(.*)' $delimEnd '(.*)' ] | str join '')
  let replaceText = $"\$1($tableText)\$3"
  ^rg --multiline $regexString "README.md" --replace $replaceText | save --raw README2.md
  mv -f README2.md README.md

  do -i { ^git commit -m "auto-update: updated readme" "./README.md" }
}

def flakeAdvance [] {
  ^nix flake update --commit-lock-file
}

def gitPush [] {
  print -e ":: git push origin HEAD"
  ^git push origin HEAD
}

def "main build" [--cache] {
  if $cache { $env.cachesuffix = "(Will be uploaded to cachix)" } else { $env.cachesuffix = "(Won't be uploaded to cachix)" }
  print -e $":: nix build bundle ($env.cachesuffix)"
  rm -rf result*
  ^nix build --keep-going $".#bundle.($system)"
  if $cache {
    ^ls -d result* | ^tee "/dev/stderr" | cachix push $"($env.CACHIX_CACHE)"
  }

  rm -rf result*
  print -e $":: nix build devshell-inputDrv ($env.cachesuffix)"
  ^nix build --keep-going $".#devShells.($system).default.inputDerivation"
  if $cache {
    print -e $":: Uploading outputs from `devShells.($system).default.inputDerivation` to cachix ($env.CACHIX_CACHE)"
    ^ls -d result* | ^tee "/dev/stderr" | cachix push $"($env.CACHIX_CACHE)"
  }
}

def "main advance" [] {
  flakeAdvance
  main build --cache=true
  gitPush
}

def "main update" [packageName?: string] {
  print -e ":: update"
  if $packageName == null {
    flakeAdvance
    updatePkgs
    main build --cache=true
    main rereadme
    gitPush
  } else {
    updatePkg $packageName
  }
}

def "main check" [packageName?: string] {
  print -e ":: ci checks"
  main build --cache=false
  main rereadme
}

def main [] {
  print -e "commands: [advance, update, build]"
}
