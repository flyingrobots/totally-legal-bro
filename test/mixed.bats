#!/usr/bin/env bats
# SPDX-License-Identifier: Apache-2.0
# Copyright © 2026 James Ross <james@flyingrobots.dev>

load test_helper.bash

setup() {
  cd "$BATS_TEST_TMPDIR"
  git init -q
  create_config
}

@test "sources: check, report and fix agree on tracked files and literal exclusions" {
  printf '%s\n' '{"requiredLicense":"MIT","ownerName":"Test Owner","headerExcludes":["archive/","frozen.py"]}' > .legalbro.json
  create_source_file "archive/old.py"
  create_source_file "frozen.py"
  create_source_file "archive2/a b.mts"
  create_source_file "query.sql" "SELECT 1;"
  create_source_file "select.jq" "."
  printf 'ignored.sh\n' > .gitignore
  touch ignored.sh local.sh
  ln -s local.sh link.sh
  git add link.sh
  for cmd in check report; do
    run_tlb --json "$cmd"
    jq -e '.headers | .total == 3 and .files == ["archive2/a b.mts","query.sql","select.jq"]' <<< "$output"
  done
  totally-legal-bro fix --headers-only
  grep -Fq ' * SPDX-License-Identifier: MIT' "archive2/a b.mts"
  grep -q '^-- SPDX' query.sql
  grep -q '^# SPDX' select.jq
  git diff --exit-code -- archive/ frozen.py link.sh
  [ ! -s local.sh ] && [ ! -s ignored.sh ]
  run_tlb --json check
  jq -e '.headers | .total == 3 and .files == [] and .status == "pass"' <<< "$output"
}

@test "sources: an empty index never enables filesystem traversal" {
  touch scratch.py
  totally-legal-bro fix --headers-only
  [ ! -s scratch.py ]
}

@test "sources: a failed Git listing cannot pass or rewrite untracked files" {
  touch scratch.py
  export GIT_CMD=false
  run_tlb fix --headers-only
  [ "$status" -ne 0 ]
  [ ! -s scratch.py ]
  assert_output_not_contains "No issues found"
}

@test "sources: reject exclusions outside the checkout" {
  printf '%s\n' '{"requiredLicense":"MIT","ownerName":"Test Owner","headerExcludes":["../out"]}' > .legalbro.json
  run_tlb fix --headers-only
  [ "$status" -ne 0 ]
  assert_output_contains "headerExcludes"
}

@test "sources: shebang, mode and bytes survive repeated fixes" {
  printf '#!/bin/sh\nexit 0\n' > run.sh
  chmod 751 run.sh
  git add run.sh
  totally-legal-bro fix --headers-only
  [ "$(head -n 1 run.sh)" = '#!/bin/sh' ]
  [ "$(find run.sh -perm 0751)" = run.sh ]
  git add run.sh
  totally-legal-bro fix --headers-only
  git diff --exit-code -- run.sh
}

@test "sources: Git filenames with newlines remain single paths" {
  local name=$'a\nb.py'
  create_source_file "$name" 'pass'
  run_tlb --json check
  jq -e --arg path "$name" '.headers.files == [$path]' <<< "$output"
  totally-legal-bro fix --headers-only
  grep -q '^# SPDX' "$name"
}

@test "npm: a package without dependencies needs no installation or allowlist" {
  echo '{"requiredLicense":"MIT","ownerName":"Test Owner"}' > .legalbro.json
  echo '{"private":true,"dependencies":{}}' > package.json
  run_tlb --json check
  jq -e '.dependencies | .status == "pass" and .manifests == ["package.json:npm"]' <<< "$output"
}

@test "npm: require evidence for declared dependencies beside each manifest" {
  mkdir -p sub/node_modules/@vendor/pkg node_modules/unrelated
  echo '{"dependencies":{"@vendor/pkg":"1"}}' > sub/package.json
  echo '{"license":"MIT"}' > node_modules/unrelated/package.json
  run_tlb --json check --manifests sub/package.json
  jq -e '.dependencies.status == "fail"' <<< "$output"
  echo '{"name":"@vendor/pkg","license":"MIT"}' > sub/node_modules/@vendor/pkg/package.json
  run_tlb --json check --manifests sub/package.json
  jq -e '.dependencies.status == "pass"' <<< "$output"
  echo '{"name":"@vendor/pkg","version":"1","license":"GPL-3.0"}' > sub/node_modules/@vendor/pkg/package.json
  run_tlb --json check --manifests sub/package.json
  jq -e '.dependencies.violations == ["@vendor/pkg@1 (GPL-3.0)"]' <<< "$output"
}

fake_cargo() {
  touch Cargo.toml
  cat > cargo <<'CARGO'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$PWD" > "$FIXTURE_ROOT/cargo-cwd"
[[ "$#" == 7 && "$*" == "metadata --offline --locked --format-version 1 --manifest-path $EXPECTED_MANIFEST" ]]
cat "$FIXTURE_ROOT/metadata.json"
CARGO
  chmod +x cargo
  export FIXTURE_ROOT="$PWD" EXPECTED_MANIFEST=Cargo.toml
  export PATH="$PWD:$PATH"
}

@test "cargo: enforce locked offline metadata and exclude workspace members" {
  fake_cargo
  echo '{"workspace_members":["root"],"packages":[{"id":"root"},{"id":"lib","name":"lib","version":"1","license":"MIT"}]}' > metadata.json
  run_tlb --json check
  jq -e '.dependencies.status == "pass"' <<< "$output"
  echo '{"workspace_members":["root"],"packages":[{"id":"root"},{"id":"lib","name":"lib","version":"1","license":"GPL-3.0"}]}' > metadata.json
  run_tlb --json report
  jq -e '.dependencies | .status == "fail" and .violations == ["lib@1 (GPL-3.0)"]' <<< "$output"
}

@test "cargo: missing and invalid metadata fail closed" {
  fake_cargo
  run_tlb --json check
  jq -e '.dependencies.status == "fail"' <<< "$output"
  echo '{}' > metadata.json
  run_tlb --json check
  jq -e '.dependencies.status == "fail"' <<< "$output"
}

@test "npm: optional dependencies and optional peers may be absent but installed licenses count" {
  cat > package.json <<'PACKAGE'
{
  "dependencies": {"required":"1", "platform":"1"},
  "optionalDependencies": {"platform":"1", "extra":"1"},
  "peerDependencies": {"extension":"1"},
  "peerDependenciesMeta": {"extension":{"optional":true}}
}
PACKAGE
  mkdir -p node_modules/required
  echo '{"name":"required","license":"MIT"}' > node_modules/required/package.json
  run_tlb --json check
  jq -e '.dependencies.status == "pass"' <<< "$output"
  mkdir -p node_modules/extension
  echo '{"name":"extension","version":"1","license":"GPL-3.0"}' > node_modules/extension/package.json
  run_tlb --json check
  jq -e '.dependencies.violations == ["extension@1 (GPL-3.0)"]' <<< "$output"
}

@test "cargo: read nested manifests from outside the checkout" {
  skip "Pending isolated Cargo invocation"
  fake_cargo
  mkdir 'rust project'
  touch 'rust project/Cargo.toml'
  export EXPECTED_MANIFEST="$PWD/rust project/Cargo.toml"
  echo '{"workspace_members":["root"],"packages":[{"id":"root"}]}' > metadata.json
  run_tlb --json check --manifests "rust project/Cargo.toml"
  [ "$(cat cargo-cwd)" = / ]
  jq -e '.dependencies.status == "pass"' <<< "$output"
}
