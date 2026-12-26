#!/usr/bin/env bats
# SPDX-License-Identifier: Apache-2.0
# Copyright © 2026 James Ross

load test_helper.bash

setup() {
  cd "$BATS_TEST_TMPDIR"
  git init -q
  hook=.git/hooks/pre-commit
}

@test "init: preserve backslashes and reject blank required answers" {
  skip "Pending init preservation in #5"
  printf '%s\n' '   ' MIT '   ' 'Acme\Tools' 'BSD\test' '  ' n n | totally-legal-bro init
  jq -e '.requiredLicense == "MIT" and .ownerName == "Acme\\Tools" and .dependencyPolicy == ["BSD\\test"]' .legalbro.json
}

@test "init: keep hook and workflow answers independent" {
  skip "Pending init preservation in #5"
  printf '%s\n' MIT Example '' n n | totally-legal-bro init
  [ ! -e "$hook" ]
  [ ! -e .github/workflows/legal-bro.yml ]
  printf '%s\n' y MIT Example '' n y | totally-legal-bro init
  [ ! -e "$hook" ]
  [ -s .github/workflows/legal-bro.yml ]
}

@test "init: back up the original hook once and keep repeat setup byte-identical" {
  skip "Pending init preservation in #5"
  printf '#!/bin/sh\necho original\n' > "$hook"
  chmod 0751 "$hook"
  cp "$hook" original
  printf '%s\n' MIT Example '' y n | totally-legal-bro init
  cmp original "$hook.bak"
  [ -x "$hook.bak" ]
  [ -x "$hook" ]
  grep -Fxq 'echo original' "$hook"
  grep -Fq 'totally-legal-bro check || exit 1' "$hook"
  [ ! -e .github/workflows/legal-bro.yml ]
  cp "$hook" installed
  printf '%s\n' y MIT Example '' y n | totally-legal-bro init
  cmp installed "$hook"
  cmp original "$hook.bak"
  [ "$(find .git/hooks -name 'pre-commit.bak*' | wc -l)" -eq 1 ]
}

@test "init: preserve an older backup when a different hook needs a new one" {
  skip "Pending init preservation in #5"
  printf 'previous backup\n' > "$hook.bak"
  printf '#!/bin/sh\necho current\n' > "$hook"
  chmod +x "$hook"
  cp "$hook" original
  printf '%s\n' MIT Example '' y n | totally-legal-bro init
  grep -Fxq 'previous backup' "$hook.bak"
  cmp original "$hook.bak.1"
}

@test "init: leave an already configured hook alone" {
  printf '#!/bin/sh\necho first\ntotally-legal-bro check\necho last\n' > "$hook"
  chmod +x "$hook"
  cp "$hook" original
  printf '%s\n' MIT Example '' y n | totally-legal-bro init
  cmp original "$hook"
  [ ! -e "$hook.bak" ]
}

@test "init: refuse to append through a linked hook" {
  skip "Pending init preservation in #5"
  printf '#!/bin/sh\necho unchanged\n' > original
  cp original external
  ln -s "$PWD/external" "$hook"
  run totally-legal-bro init <<< $'MIT\nExample\n\ny\nn'
  [ "$status" -ne 0 ]
  cmp original external
  [ -L "$hook" ]
  [ ! -e "$hook.bak" ]
}

@test "init: full yes and no answers apply only to the requested action" {
  skip "Pending init preservation in #5"
  create_config
  printf '%s\n' yes MIT 'New Owner' '' no no | totally-legal-bro init
  jq -e '.ownerName == "New Owner"' .legalbro.json
  [ ! -e "$hook" ]
  [ ! -e .github/workflows/legal-bro.yml ]
}
