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

# Commit date and time of `rev`, every tag with its date, and the tags that are
# ancestors of `rev`, read from a clone in `tmp`
def fetchRevTags [verinfo: record, rev: string, tmp: string] {
  if ("repo_git" in ($verinfo | columns)) {
    ^git -C $tmp init --quiet
    ^git -C $tmp fetch --quiet --filter=tree:0 --tags $verinfo.repo_git $rev
    # `git log`, not `git show`, which reads the tree and so lazily fetches it from the remote
    let commit = (
      ^git -C $tmp -c log.showSignature=false log -1 --format=%cs%x09%ct FETCH_HEAD
      | str trim | split row "\t"
    )
    {
      date: $commit.0
      time: ($commit.1 | into int)
      tags: (
        ^git -C $tmp for-each-ref refs/tags '--format=%(refname:strip=2)%09%(creatordate:unix)'
        | lines | split column "\t" tag time
      )
      ancestors: (^git -C $tmp tag --merged FETCH_HEAD | lines)
    }
  } else {
    let repo = $"($tmp)/repo"
    ^hg clone --quiet --noupdate $verinfo.repo_hg $repo
    let commit = (
      ^hg log --repository $repo --rev $rev --template '{date|shortdate}\t{date|hgdate}'
      | str trim | split row "\t"
    )
    {
      date: $commit.0
      time: ($commit.1 | split row " " | first | into int)
      tags: (
        ^hg log --repository $repo --rev 'tag()' --template '{tags % "{tag}\t{date|hgdate}\n"}'
        | lines | split column "\t" tag time
        | update time { |t| $t.time | split row " " | first }
      )
      ancestors: (
        ^hg log --repository $repo --rev $"::($rev) and tag\(\)" --template '{tags % "{tag}\n"}'
        | lines
      )
    }
  }
}

# `tag` as a version, without `prefix` or a leading "v"; null when it does not look like one
def releaseVersion [tag: string, prefix: string] {
  mut version = $tag
  if ($prefix != "" and ($version | str starts-with $prefix)) {
    $version = ($version | str substring ($prefix | str length)..)
  }
  $version = ($version | str replace --regex '^v(\d)' '$1')
  if ($version =~ '^\d[0-9A-Za-z.+_-]*$') { $version } else { null }
}

# Highest of `versions` by `sort -V`, with a pre-release (1.0-rc1) below its release (1.0)
def highestVersion [versions: list<string>] {
  let keyed = ($versions | each { |v|
    {key: ($v | str replace --regex '(?i)[-_.]?(alpha|beta|pre|rc)' '~$1'), version: $v}
  })
  let top = ($keyed | get key | str join "\n" | ^sort -V | lines | last)
  $keyed | where key == $top | first | get version
}

# Commit date (YYYY-MM-DD) of `rev` and the last release preceding it, used in the
# package version, see pkgs/version.nix. The last release is the highest version among
# the tags that are ancestors of `rev` or were created no later than it, so that releases
# tagged on release branches count too, as every package here follows its main branch.
# Tags are read without `tagPrefix` or a leading "v", and ones that do not look like a
# version are ignored; it is "0" when there is none.
def getRevInfo [verinfo: record, rev: string] {
  let tmp = (^mktemp -d | str trim)
  let raw = (try { fetchRevTags $verinfo $rev $tmp } catch { |err|
    rm -rf $tmp
    error make { msg: $err.msg }
  })
  rm -rf $tmp

  if not ($raw.date =~ '^\d{4}-\d{2}-\d{2}$') {
    error make { msg: $"unexpected commit date for ($rev): ($raw.date)" }
  }
  let prefix = ($verinfo.tagPrefix? | default "")
  let candidates = (
    $raw.tags | where { |t| ($t.time | into int) <= $raw.time } | get tag
    | append $raw.ancestors | uniq
  )
  let versions = ($candidates | each { |t| releaseVersion $t $prefix } | compact)
  {
    date: $raw.date
    lastRelease: (if ($versions | is-empty) { "0" } else { highestVersion $versions })
  }
}

# Set `name = "value";` in a metadata.nix, inserting it after the `after` field when absent
def setField [position: string, name: string, value: string, after: string] {
  let lines = (open --raw $position | lines)
  let line = $'  ($name) = "($value)";'
  let fieldRe = { |field| $'^\s*($field)\s*=\s*"[^"]*";\s*$' }
  let updated = (
    if ($lines | any { |l| $l =~ (do $fieldRe $name) }) {
      $lines | each { |l| if ($l =~ (do $fieldRe $name)) { $line } else { $l } }
    } else {
      let index = ($lines | enumerate | where { |e| $e.item =~ (do $fieldRe $after) } | get index)
      if ($index | is-empty) {
        error make { msg: $"($position): no `($after)` field to add `($name)` after" }
      }
      $lines | insert (($index | first) + 1) $line
    }
  )
  ($updated | str join "\n") ++ "\n" | save --force $position
  if $line not-in (open --raw $position | lines) {
    error make { msg: $"($position): failed to set `($name)`" }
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
    let result = (
      if ("repo_git" in ($verinfo | transpose | get column0)) {
        ^git ls-remote $verinfo.repo_git $"refs/heads/($verinfo.branch)" | complete
      } else if ( "repo_hg" in ($verinfo | transpose | get column0) ) {
        ^hg identify $verinfo.repo_hg -r $verinfo.branch | complete
      } else {
        error make { msg: "unknown repo type" }
      }
    )
    let newrev = ($result.stdout | str trim | str replace --regex '(\s+)(.*)$' "")
    if $result.exit_code != 0 or $newrev !~ '^[0-9a-f]+$' {
      let reason = (
        if $result.exit_code != 0 { $result.stderr | str trim } else { $"no branch ($verinfo.branch)" }
      )
      print -e $"(ansi light_red) update ($packageName) - skipped, could not read the latest rev: ($reason)(ansi reset)"
      return null
    }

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
      let info = (try { getRevInfo $verinfo $newrev } catch { |err|
        print -e $"(ansi light_red) update ($packageName) - skipped, could not read ($newrev): ($err.msg)(ansi reset)"
        null
      })
      if $info == null { return null }

      do -c { ^sd -s $"($verinfo.rev)" $"($newrev)" $"($position)" }
      setField $position "date" $info.date "rev"
      setField $position "lastRelease" $info.lastRelease "date"
      print -e {
        packageName: $packageName
        oldrev: $verinfo.rev, newrev: $newrev
        olddate: ($verinfo.date? | default "-"), newdate: $info.date
        oldLastRelease: ($verinfo.lastRelease? | default "-"), newLastRelease: $info.lastRelease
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
# metadata.nix lacks them, e.g. a newly added package; with --all, recompute them
# for every package
def "main backfill" [--all] {
  let positions = (
    ls pkgs/*/metadata.nix | get name
    | where { |p| ($p | path dirname | path type) != "symlink" }
  )
  mut failed = []
  for position in $positions {
    let verinfo = (^nix eval --json -f $position | str trim | from json)
    let missing = (["date" "lastRelease"] | where { |f| $all or $f not-in ($verinfo | columns) })
    if ($missing | is-empty) { continue }

    let info = (try { getRevInfo $verinfo $verinfo.rev } catch { |err|
      print -e $"(ansi light_red) backfill ($position) - failed, rerun to retry: ($err.msg)(ansi reset)"
      null
    })
    if $info == null {
      $failed = ($failed | append $position)
      continue
    }
    if "date" in $missing { setField $position "date" $info.date "rev" }
    if "lastRelease" in $missing { setField $position "lastRelease" $info.lastRelease "date" }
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
  print -e "commands: [advance, update, build, check, rereadme, backfill]"
}
