#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Copyright © 2025 James Ross <james@flyingrobots.dev>

# Dependency scanning utilities

# Returns JSON with keys: status (pass|fail|warn|skip), manifests[], violations[], notes[]
function scan_dependencies() {
    local override_manifests="${1:-}"
    local manifests=()

    if ! declare -F get_dependency_policy >/dev/null 2>&1; then
        echo "get_dependency_policy is not defined"
        return 1
    fi

    if [[ -n "${override_manifests}" ]]; then
        IFS=',' read -r -a user_manifests <<< "${override_manifests}"
        for m in "${user_manifests[@]}"; do
            local pm
            pm=$(detect_pm "${m}")
            [[ -n "${pm}" ]] && manifests+=("${m}:${pm}")
        done
    else
        [[ -f "package.json" ]] && manifests+=("package.json:npm")
        [[ -f "requirements.txt" ]] && manifests+=("requirements.txt:pip")
        [[ -f "Cargo.toml" ]] && manifests+=("Cargo.toml:cargo")
        [[ -f "go.mod" ]] && manifests+=("go.mod:go")
    fi

    if [[ ${#manifests[@]} -eq 0 ]]; then
        jq -n '{status:"skip", manifests:[], violations:[], notes:["No dependency manifests found"]}'
        return
    fi

    local policy manifest_info manifest pm
    local -a violations=() notes=()
    local status=pass
    policy=$(get_dependency_policy)

    for manifest_info in "${manifests[@]}"; do
        manifest=${manifest_info%:*}
        pm=${manifest_info##*:}
        case "$pm" in
            npm) scan_npm "$manifest" ;;
            cargo) scan_cargo "$manifest" ;;
            *) notes+=("$pm license scanning is unsupported") ;;
        esac
    done
    if (( ${#violations[@]} )); then
        status=fail
    elif (( ${#notes[@]} )); then
        status=warn
    fi

    local m_json v_json n_json
    m_json=$(array_to_json "${manifests[@]}")
    v_json=$(array_to_json "${violations[@]}")
    n_json=$(array_to_json "${notes[@]}")

    jq -n \
        --arg status "${status}" \
        --argjson m "${m_json}" \
        --argjson v "${v_json}" \
        --argjson n "${n_json}" \
        '{status:$status, manifests:$m, violations:$v, notes:$n}'
}

function detect_pm() {
    local file="$1"
    # Returns empty string for unknown manifests (silent by default); pass a second arg to emit a warning to stderr.
    case "${file}" in
        *package.json) echo "npm" ;;
        *requirements.txt) echo "pip" ;;
        *Cargo.toml) echo "cargo" ;;
        *go.mod) echo "go" ;;
        *)
            if [[ -n "${2:-}" ]]; then
                echo "WARN: Unrecognized manifest '${file}'" >&2
            fi
            echo ""
            ;;
    esac
}

function array_to_json() {
    jq -n --args '$ARGS.positional' -- "$@"
}

# The collectors append to scan_dependencies' local notes and violations.
function scan_npm() {
    local manifest=$1 modules declared pkgfile listing
    modules="$(dirname "$manifest")/node_modules"
    if [[ ! -f $manifest ]]; then
        violations+=("Missing manifest $manifest")
        declared='[]'
    elif ! declared=$(jq -ce '
        def package_names:
            if . == null then [] elif type == "object" then keys
            else error("invalid dependencies") end;
        if type != "object" then error("invalid package") else
            . as $pkg |
            (.optionalDependencies | package_names) as $optional |
            ((.dependencies | package_names) - $optional) +
            (.devDependencies | package_names) +
            (((.peerDependencies | package_names) - $optional) |
                map(select($pkg.peerDependenciesMeta[.].optional != true))) | unique
        end' "$manifest" 2>/dev/null); then
        violations+=("Invalid npm manifest $manifest")
        return
    elif jq -e '.workspaces or .bundledDependencies or .bundleDependencies' "$manifest" >/dev/null; then
        notes+=("Workspace or bundled dependency coverage is incomplete for $manifest")
    elif [[ $declared == '[]' && ! -d $modules && ! -L $modules ]]; then
        return 0
    fi

    if [[ -L $modules ]]; then
        violations+=("Linked npm directory $modules")
        return
    elif [[ ! -d $modules ]]; then
        violations+=("$manifest node_modules missing. Install dependencies before checking.")
        return
    fi

    local package
    while IFS= read -r package; do
        if [[ ! $package =~ ^(@[^/]+/)?[^./][^/]*$ || ! -f $modules/$package/package.json ]]; then
            violations+=("$manifest missing installed metadata for $package")
        fi
    done < <(jq -r '.[]' <<< "$declared")
    if [[ -z $policy ]]; then
        notes+=("No dependencyPolicy defined for $manifest")
    fi

    # Select package roots, including scoped and nested installs. Ignore files
    # such as example/package.json inside the installed package.
    listing=$(mktemp)
    if ! find "$modules" \( -type l -o \( -type f -name package.json \) \) -print0 > "$listing"; then
        violations+=("Cannot enumerate packages for $manifest")
    fi
    while IFS= read -r -d '' pkgfile; do
        # Reject links at dependency boundaries that find will not traverse.
        # Ordinary executable links in node_modules/.bin are unrelated.
        if [[ -L $pkgfile ]]; then
            if [[ $pkgfile =~ /node_modules(/(@[^/]+/)?[^/]+(/package\.json)?)?$ ]]; then
                violations+=("Linked npm metadata or package $pkgfile")
            fi
            continue
        fi
        # Only the license comparison depends on the policy. Links always
        # invalidate the evidence, including for report with no allowlist.
        [[ -n $policy && $pkgfile =~ /node_modules/(@[^/]+/)?[^/]+/package\.json$ ]] || continue
        if ! check_packages npm < "$pkgfile"; then
            violations+=("Invalid npm package metadata in $pkgfile")
        fi
    done < "$listing"
    rm "$listing"
}

function scan_cargo() {
    local manifest=$1 metadata
    if [[ -z $policy ]]; then
        notes+=("No dependencyPolicy defined for $manifest")
        return
    fi
    # Cargo discovers local configuration from its working directory. Only
    # the host's toolchain and Cargo home belong to the scanner's environment.
    local path=$manifest
    [[ $path == /* ]] || path=$PWD/$path
    if ! metadata=$(cd / && cargo metadata --offline --locked --format-version 1 --manifest-path "$path" 2>/dev/null); then
        violations+=("Cannot obtain locked offline metadata for $manifest. Check Cargo, the lockfile and the local cache.")
        return
    fi
    if ! check_packages cargo <<< "$metadata"; then
        violations+=("Invalid offline Cargo metadata for $manifest")
    fi
}

# Match entire SPDX strings, including expressions. Missing declarations
# cannot serve as license evidence even if a policy includes UNKNOWN.
function check_packages() {
    local kind=$1 rejected item
    if ! rejected=$(jq -ecs --arg kind "$kind" --arg policy "$policy" '
        def dependencies:
            if length != 1 then error("expected one document")
            elif $kind == "npm" then .
            else
                .[0] |
                if (.workspace_members | type != "array" or length == 0) or
                   (.packages | type != "array" or length == 0) or
                   any(.packages[]; .id | type != "string")
                then error("invalid metadata") else
                    .workspace_members as $members |
                    [.packages[] | select(.id as $id | $members | index($id) == null)]
                end
            end;
        ($policy | split("\n")) as $allowed |
        [ dependencies[] |
          select((.license | type != "string" or length == 0) or
                 (.license as $license | $allowed | index($license) == null)) |
          "\(.name // "unknown")@\(.version // "") (\(.license // "UNKNOWN"))" ]
    ' 2>/dev/null); then
        return 1
    fi
    while IFS= read -r item; do
        violations+=("$item")
    done < <(jq -r '.[]' <<< "$rejected")
}
