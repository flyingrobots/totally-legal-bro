#!/usr/bin/env bash

# SPDX-License-Identifier: Apache-2.0
# Copyright © 2025 James Ross <james@flyingrobots.dev>

# Check command: Validate LICENSE, headers, and dependencies

# Shared dependency scanning helpers
source "${LIB_DIR}/deps.sh"
source "${LIB_DIR}/sources.sh"

# Global state for tracking failures
declare -i CHECK_FAILURES=0
: "${GIT_CMD:=git}"

function license_status() {
    local required_license="$1"

    if [[ ! -f "LICENSE" ]]; then
        jq -n --arg status "fail" --arg detail "LICENSE file not found" '{status:$status, detail:$detail}'
        return
    fi

    local license_base
    license_base=$(echo "${required_license}" | sed 's/-.*//; s/\..*//')

    if ! grep -qi "${license_base}" LICENSE; then
        jq -n --arg status "fail" --arg detail "LICENSE file does not contain '${required_license}'" '{status:$status, detail:$detail}'
        return
    fi

    # Placeholder detection
    local placeholder_patterns=(
        '\[Full.*text.*here\]'
        '\[.*license.*text.*\]'
        'TODO'
        'PLACEHOLDER'
        '\[yyyy\]'
        '\[name of copyright owner\]'
        '\[fullname\]'
    )

    for pattern in "${placeholder_patterns[@]}"; do
        if grep -qiE "${pattern}" LICENSE; then
            jq -n --arg status "fail" --arg detail "LICENSE contains placeholder text (${pattern})" '{status:$status, detail:$detail}'
            return
        fi
    done

    jq -n '{status:"pass", detail:"LICENSE file present"}'
}

function notice_status() {
    if [[ ! -f "NOTICE" ]]; then
        jq -n '{status:"warn", detail:"NOTICE file not found (optional)"}'
    else
        jq -n '{status:"pass", detail:"NOTICE present"}'
    fi
}

function readme_status() {
    local required_license="$1"

    if [[ ! -f "README.md" ]]; then
        jq -n '{status:"fail", detail:"README.md not found"}'
        return
    fi

    if ! grep -qi "license" README.md || ! grep -qi "${required_license}" README.md; then
        jq -n --arg status "fail" --arg detail "README.md should mention the license (${required_license})" '{status:$status, detail:$detail}'
        return
    fi

    jq -n '{status:"pass", detail:"README license section present"}'
}

function headers_status() {
    local required_license="$1"
    local owner_name="$2"

    local file status=pass
    local -a missing_files=() unreadable=()
    load_sources || return 1
    for file in "${SOURCE_FILES[@]}"; do
        if has_header "$file" "$required_license" "$owner_name"; then
            continue
        elif [[ $? -eq 2 ]]; then
            unreadable+=("$file")
        else
            missing_files+=("$file")
        fi
        status=fail
    done
    local missing=${#missing_files[@]} total=${#SOURCE_FILES[@]}
    local detail_msg="${missing}/${total} files missing headers"
    if [[ $total -eq 0 ]]; then
        detail_msg="No source files found"
    fi
    if [[ ${missing} -gt 0 ]]; then
        detail_msg="${detail_msg}; missing proper headers"
    fi

    if (( ${#unreadable[@]} )); then
        detail_msg+=", ${#unreadable[@]} unreadable"
    fi
    jq -n \
        --arg status "${status}" \
        --arg detail "${detail_msg}" \
        --argjson unreadable "$(array_to_json "${unreadable[@]}")" \
        --argjson total "${total}" \
        --argjson missing "${missing}" \
        --argjson files "$(array_to_json "${missing_files[@]}")" \
        '{status:$status, detail:$detail, total:$total, missing:$missing, files:$files, unreadable:$unreadable}'
}

function cmd_check() {
    if [[ "${OUTPUT_JSON}" -eq 0 ]]; then
        echo -e "${BLUE}🔍 Running legal compliance checks...${NC}"
        echo ""
    fi

    local manifest_override=""

    while [[ $# -gt 0 ]]; do
        case "$1" in
            --manifests)
                manifest_override="$2"
                shift 2
                ;;
            *)
                shift
                ;;
        esac
    done

    # Validate config exists
    if ! validate_config "${CONFIG_FILE}"; then
        exit 1
    fi

    local required_license
    local owner_name

    required_license=$(get_config "requiredLicense")
    owner_name=$(get_config "ownerName")
    if [[ "${OUTPUT_JSON}" -eq 0 ]]; then
        echo "Config: License=${required_license}, Owner=${owner_name}"
        echo ""
    fi

    local lic_json notice_json readme_json headers_json deps_json

    lic_json=$(license_status "${required_license}")
    notice_json=$(notice_status)
    readme_json=$(readme_status "${required_license}")
    headers_json=$(headers_status "${required_license}" "${owner_name}")
    deps_json=$(scan_dependencies "${manifest_override}")

    if [[ "${OUTPUT_JSON}" -eq 1 ]]; then
        jq -n \
            --argjson license "${lic_json}" \
            --argjson notice "${notice_json}" \
            --argjson readme "${readme_json}" \
            --argjson headers "${headers_json}" \
            --argjson dependencies "${deps_json}" \
            '{license:$license, notice:$notice, readme:$readme, headers:$headers, dependencies:$dependencies}'
        for s in "${lic_json}" "${notice_json}" "${readme_json}" "${headers_json}" "${deps_json}"; do
            status=$(echo "${s}" | jq -r '.status')
            if [[ "${status}" == "fail" ]]; then
                : $((CHECK_FAILURES++))
            elif [[ "${status}" == "warn" ]]; then
                : $((CHECK_FAILURES++))
            fi
        done
    else
        render_status "LICENSE" "${lic_json}"
        render_status "NOTICE" "${notice_json}"
        render_status "README" "${readme_json}"
        render_headers_status "${headers_json}"
        render_deps_status "${deps_json}"
    fi

    if [[ "${OUTPUT_JSON}" -eq 0 ]]; then
        echo ""
        if [[ ${CHECK_FAILURES} -eq 0 ]]; then
            echo -e "${GREEN}✓ All checks passed!${NC}"
            exit 0
        else
            echo -e "${RED}✗ ${CHECK_FAILURES} check(s) failed${NC}"
            echo ""
            echo "Run 'totally-legal-bro fix' to auto-fix common issues"
            exit 1
        fi
    else
        # JSON mode: exit code reflects failures
        [[ ${CHECK_FAILURES} -eq 0 ]] && exit 0 || exit 1
    fi
}

function render_status() {
    local label="$1"
    local json="$2"
    local status detail
    status=$(echo "${json}" | jq -r '.status')
    detail=$(echo "${json}" | jq -r '.detail')

    local color="${GREEN}PASS${NC}"
    if [[ "${status}" == "fail" ]]; then
        color="${RED}FAIL${NC}"
        : $((CHECK_FAILURES++))
    elif [[ "${status}" == "warn" ]]; then
        color="${YELLOW}WARN${NC}"
    fi

    echo "${label}: ${color} - ${detail}"
}

function render_headers_status() {
    local json="$1"
    local status detail missing
    status=$(echo "${json}" | jq -r '.status')
    detail=$(echo "${json}" | jq -r '.detail')
    missing=$(echo "${json}" | jq -r '.missing')

    local color="${GREEN}PASS${NC}"
    if [[ "${status}" == "fail" ]]; then
        color="${RED}FAIL${NC}"
        : $((CHECK_FAILURES++))
    fi

    echo "Headers: ${color} - ${detail}"
    jq -r '.unreadable[] | "  Cannot read " + .' <<< "$json"
    if [[ ${missing} -gt 0 ]]; then
        echo "  Files missing headers:"
        echo "${json}" | jq -r '.files[]' | sed 's/^/    → /'
    fi
}

function render_deps_status() {
    local json="$1"
    local status
    status=$(echo "${json}" | jq -r '.status')
    local color="${GREEN}PASS${NC}"
    if [[ "${status}" == "fail" ]]; then
        color="${RED}FAIL${NC}"
        : $((CHECK_FAILURES++))
    elif [[ "${status}" == "warn" ]]; then
        color="${YELLOW}WARN${NC}"
        : $((CHECK_FAILURES++))
    elif [[ "${status}" == "skip" ]]; then
        color="${YELLOW}SKIP${NC}"
    fi

    echo "Dependencies: ${color}"
    echo "${json}" | jq -r '.notes[]? | "  • " + .' 
    if [[ "${status}" == "fail" ]]; then
        echo "  Violations:"
        echo "${json}" | jq -r '.violations[] | "    - " + .'
    fi
}
