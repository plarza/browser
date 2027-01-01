#!/bin/sh
# Unpacks our shared repositories, protocol and ui, at the commits in deps.lock into .deps/ (ignored): azalab-1 gets
# only this folder. From the checkouts beside this one, or from the forge. Both live on in aza std, whose history has these commits.
set -eu
cd "$(dirname "$0")"
repos=../..
unpack() { # repo, commit, folder
  [ "$(cat "$3/.rev" 2>/dev/null || true)" = "$2" ] && return
  from=$repos/std
  if ! git -C "$from" cat-file -e "$2" 2>/dev/null; then
    from=.deps/.forge/std; [ -d "$from" ] || git clone -q --bare "https://git.aza.network/aza/std" "$from"
    git -C "$from" fetch -q origin "$2"
  fi
  rm -rf "$3"; mkdir -p "$3"
  git -C "$from" archive "$2" | tar -xm -C "$3"  # stamped now: cargo goes by time
  echo "$2" > "$3/.rev"
}
while read -r name rev; do unpack "$name" "$rev" ".deps/$name"; done < deps.lock
