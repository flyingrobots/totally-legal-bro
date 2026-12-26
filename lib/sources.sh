#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Copyright © 2026 James Ross <james@flyingrobots.dev>

# Keep Git's NUL framing until each filename is in its own array element.
# A failed listing is different from a successful empty listing.
load_sources() {
  local path parent listing
  local -a filters=()
  SOURCE_FILES=()
  while IFS= read -r path; do
    filters+=(":(exclude,literal)$path")
  done < <(jq -r '.headerExcludes[]?' "$CONFIG_FILE")

  listing=$(mktemp) || return 1
  if ! "$GIT_CMD" ls-files --cached -z -- "${filters[@]}" >"$listing"; then
    rm "$listing"
    echo "Cannot list tracked sources. Run from the Git checkout." >&2
    return 1
  fi
  while IFS= read -r -d '' path; do
    case "$path" in
    *.sh | *.bash | *.py | *.js | *.ts | *.mts | *.tsx | *.jsx | *.go | *.rs | *.c | *.cpp | *.h | *.hpp | *.java | *.rb | *.php | *.tex | *.sql | *.jq) ;;
    *) continue ;;
    esac
    # A working-tree symlink may replace an entire indexed directory.
    parent=$path
    while [[ $parent == */* ]]; do
      parent=${parent%/*}
      [[ ! -L $parent ]] || continue 2
    done
    [[ -f $path && ! -L $path ]] || continue
    SOURCE_FILES+=("$path")
  done <"$listing"
  rm "$listing"
}

has_header() {
  local file=$1 license=$2 owner=$3 header line
  local spdx=false copyright=false
  local suffix='([[:space:]]+WITH[[:space:]]+[[:alnum:].-]+)?[[:space:]]*(\*/)?[[:space:]]*$'
  header=$(head -n 20 "./$file" 2>/dev/null) || return 2
  while IFS= read -r line; do
    if [[ $line =~ SPDX-License-Identifier:[[:space:]]*"$license"$suffix ]]; then
      spdx=true
    fi
    if [[ $line == *Copyright*'©'*"$owner"* || $line == *Copyright*'(c)'*"$owner"* ]]; then
      copyright=true
    fi
  done <<<"$header"
  [[ $spdx == true && $copyright == true ]]
}
