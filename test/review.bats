#!/usr/bin/env bats
# SPDX-License-Identifier: Apache-2.0
# Copyright © 2026 James Ross <james@flyingrobots.dev>

load test_helper.bash

setup() {
  cd "$BATS_TEST_TMPDIR"
  git init -q
  create_config
}

@test "npm: optional overrides peers without relaxing required peers or dev dependencies" {
  echo '{"peerDependencies":{"platform":"1","peer":"1"},"optionalDependencies":{"platform":"1"},"devDependencies":{"dev":"1"}}' > package.json
  mkdir node_modules
  run_tlb --json check
  jq -e '.dependencies | .status == "fail" and (.violations | length) == 2' <<< "$output"
  for package in dev peer; do
    mkdir "node_modules/$package"
    echo '{"license":"MIT"}' > "node_modules/$package/package.json"
  done
  run_tlb --json check
  jq -e '.dependencies.status == "pass"' <<< "$output"
  mkdir node_modules/platform
  echo '{"name":"platform","version":"1","license":"GPL-3.0"}' > node_modules/platform/package.json
  run_tlb --json report
  jq -e '.dependencies.violations == ["platform@1 (GPL-3.0)"]' <<< "$output"
}

@test "npm: linked evidence cannot satisfy a manifest-relative license check" {
  local idx=0 sub
  for link in node_modules node_modules/@scope node_modules/@scope/lib node_modules/@scope/lib/package.json; do
    idx=$((idx + 1))
    sub="scenario-$idx"
    mkdir -p "$sub/node_modules/@scope/lib"
    echo '{"dependencies":{"@scope/lib":"1"}}' > "$sub/package.json"
    echo '{"name":"@scope/lib","license":"GPL-3.0"}' > "$sub/node_modules/@scope/lib/package.json"
    mv "$sub/$link" "$sub/metadata"
    ln -s "$PWD/$sub/metadata" "$sub/$link"
    run_tlb --json check --manifests "$sub/package.json"
    jq -e '.dependencies | .status == "fail" and (.violations | length) > 0' <<< "$output"
  done
}

@test "fix: valid long source basenames leave room for a temporary sibling" {
  local file
  printf -v file '%0247d.py' 0
  create_source_file "$file" pass
  run_tlb fix --headers-only
  [ "$status" -eq 0 ]
  grep -q '^# SPDX-License-Identifier: MIT$' "$file"
}

@test "fix: preserve read-only mode and continue to the next source" {
  create_source_file a.sh '#!/bin/sh'
  create_source_file b.py 'pass'
  chmod 0555 a.sh
  run_tlb fix --headers-only
  [ "$status" -eq 0 ]
  [ "$(find a.sh -perm 0555)" = a.sh ]
  grep -q '^# SPDX' a.sh
  grep -q '^# SPDX' b.py
  [ -z "$(find . -name '*.legalbro.*' ! -name .legalbro.json)" ]
}

@test "headers: read errors stay distinct from missing headers and do not halt repairs" {
  create_source_file a.py 'pass'
  create_source_file b.py 'pass'
  # A command fixture makes a read failure reproducible for root in Docker.
  export REAL_HEAD
  REAL_HEAD=$(command -v head)
  cat > head <<'HEAD'
#!/usr/bin/env bash
set -euo pipefail
[[ $* != *a.py ]] || exit 1
exec "$REAL_HEAD" "$@"
HEAD
  chmod +x head
  export PATH="$PWD:$PATH"
  for cmd in check report; do
    run_tlb --json "$cmd"
    [ "$status" -ne 0 ]
    jq -e '.headers | .status == "fail" and .unreadable == ["a.py"] and .files == ["b.py"]' <<< "$output"
  done
  run_tlb fix --headers-only
  [ "$status" -ne 0 ]
  assert_output_contains "a.py"
  git diff --exit-code -- a.py
  grep -q '^# SPDX' b.py
  run_tlb report
  assert_output_contains "Valid headers: 1"
  assert_output_contains "a.py"
  assert_output_not_contains "All headers present"
}

@test "headers: a compound expression cannot pass on its first identifier" {
  printf '# SPDX-License-Identifier: MIT OR GPL-3.0-only\n# Copyright (c) 2026 Test Owner\n' > combined.py
  printf '/* SPDX-License-Identifier: MIT */\n/* Copyright (c) 2026 Test Owner */\n' > simple.ts
  printf '/* SPDX-License-Identifier: MIT WITH LLVM-exception */\n/* Copyright (c) 2026 Test Owner */\n' > exception.ts
  git add combined.py simple.ts exception.ts
  run_tlb --json check
  jq -e '.headers | .status == "fail" and .files == ["combined.py"]' <<< "$output"
}

@test "fix: a failed write leaves the original and no temporary sibling" {
  create_source_file script.sh '#!/bin/sh'
  printf '#!/bin/sh\nset -eu\nexit 1\n' > tail
  chmod +x tail
  export PATH="$PWD:$PATH"
  run_tlb fix --headers-only
  [ "$status" -ne 0 ]
  git diff --exit-code -- script.sh
  [ -z "$(find . -name '*.legalbro.*' ! -name .legalbro.json)" ]
}

@test "npm: an empty policy still rejects linked package evidence in report" {
  skip "Pending evidence and access control fixes"
  echo '{"requiredLicense":"MIT","ownerName":"Test Owner","dependencyPolicy":[]}' > .legalbro.json
  echo '{"dependencies":{"lib":"1"}}' > package.json
  mkdir node_modules actual
  echo '{"name":"lib","license":"MIT"}' > actual/package.json
  ln -s ../actual node_modules/lib
  totally-legal-bro fix --no-headers
  run_tlb --json report
  jq -e '.dependencies | .status == "fail" and (.violations | length) > 0' <<< "$output"
  [ "$status" -ne 0 ]
  run_tlb report
  [ "$status" -ne 0 ]
  assert_output_contains "NON-COMPLIANT"
}

source_acl() {
  if [[ $OSTYPE == darwin* ]]; then
    /bin/ls -le "$1" | sed '1d'
  else
    getfacl -cp "$1"
  fi
}

@test "fix: read-only replacements retain access control entries" {
  skip "Pending evidence and access control fixes"
  create_source_file acl.sh '#!/bin/sh'
  chmod 0550 acl.sh
  if [[ $OSTYPE == darwin* ]]; then
    chmod +a 'everyone deny execute' acl.sh
  else
    setfacl -m 'g::---,m::r-x' acl.sh
  fi
  local before
  before=$(source_acl acl.sh)
  [ -n "$before" ]
  run_tlb fix --headers-only
  [ "$status" -eq 0 ]
  grep -q '^# SPDX' acl.sh
  [ "$(find acl.sh -perm 0550)" = acl.sh ]
  [ "$(source_acl acl.sh)" = "$before" ]
}
