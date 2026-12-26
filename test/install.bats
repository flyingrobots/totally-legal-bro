#!/usr/bin/env bats
# SPDX-License-Identifier: Apache-2.0
# Copyright © 2026 James Ross

# Adapted from PR #2. Bats owns a separate home for every installation.
setup() {
  export HOME="$BATS_TEST_TMPDIR/home with spaces"
  unset DEST
  mkdir "$HOME"
  cd "$HOME"
  installer="$BATS_TEST_DIRNAME/../install.sh"
  destination="$HOME/.totally-legal-bro"
  printf '# Existing shell settings\n' > .bashrc
  cp .bashrc .zshrc
}

@test "install: copy a runnable CLI, libraries and license templates" {
  bash "$installer"
  [ -x "$destination/totally-legal-bro" ]
  [ -x "$destination/lib/check.sh" ]
  [ -x "$destination/lib/fix.sh" ]
  [ -f "$destination/lib/sources.sh" ]
  cmp "$BATS_TEST_DIRNAME/../licenses/templates/MIT.txt" "$destination/licenses/templates/MIT.txt"
  run "$destination/totally-legal-bro" --version
  [ "$status" -eq 0 ]
  [[ $output =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
  [ "$output" = "$("$BATS_TEST_DIRNAME/../totally-legal-bro" --version)" ]
}

@test "install: add one PATH entry to both existing profiles across repeat installs" {
  bash "$installer"
  for profile in .bashrc .zshrc; do
    grep -Fxq '# Existing shell settings' "$profile"
    [ "$(grep -Fc "$destination" "$profile")" -eq 1 ]
    cp "$profile" "$profile.first"
  done
  bash "$installer" <<< y
  cmp .bashrc.first .bashrc
  cmp .zshrc.first .zshrc
}

@test "install: declining overwrite preserves the installed command and profiles" {
  bash "$installer"
  printf 'local edit\n' > "$destination/totally-legal-bro"
  cp .bashrc before
  run bash "$installer" <<< n
  [ "$status" -ne 0 ]
  [[ $output == *"Aborting install."* ]]
  grep -Fxq 'local edit' "$destination/totally-legal-bro"
  cmp before .bashrc
  cmp before .zshrc
}

@test "install: confirming overwrite refreshes the installed command" {
  bash "$installer"
  printf 'older version\n' > "$destination/totally-legal-bro"
  bash "$installer" <<< y
  cmp "$BATS_TEST_DIRNAME/../totally-legal-bro" "$destination/totally-legal-bro"
  [ -x "$destination/totally-legal-bro" ]
}
