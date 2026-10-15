#!/usr/bin/env bash
# Verify POSIX path resolution in isolated folders, with no user configuration writes.
# Mirrors tests/verify_paths.ps1 for macOS and Linux.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd -P)"
SKILL_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd -P)"
PYTHON_BIN="$(command -v python3 || command -v python)"

TMP_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/dst-skill-paths.XXXXXX")"
TMP_ROOT="$(cd "${TMP_ROOT}" && pwd -P)"
trap 'rm -rf "${TMP_ROOT}"' EXIT

INSTALLED_SCRIPT="${TMP_ROOT}/arbitrary harness/dst-wiki-skill/scripts/resolve_paths.sh"
KNOWLEDGE_ROOT="${TMP_ROOT}/knowledge with spaces"
CONFIG_PATH="${TMP_ROOT}/user settings/config.json"
MISSING_CONFIG="${TMP_ROOT}/missing-config.json"
PASSED=0

mkdir -p "$(dirname "${INSTALLED_SCRIPT}")" "${KNOWLEDGE_ROOT}/wiki" "$(dirname "${CONFIG_PATH}")"
cp "${SKILL_ROOT}/scripts/resolve_paths.sh" "${INSTALLED_SCRIPT}"
chmod +x "${INSTALLED_SCRIPT}"
printf '# Synthetic knowledge\n' > "${KNOWLEDGE_ROOT}/wiki/index.md"

run_resolve() {
    local has_cfg=0 arg
    for arg in "$@"; do
        [[ "${arg}" == "--config-path" ]] && has_cfg=1
    done
    if [[ "${has_cfg}" -eq 0 ]]; then
        "${INSTALLED_SCRIPT}" --config-path "${MISSING_CONFIG}" "$@"
    else
        "${INSTALLED_SCRIPT}" "$@"
    fi
}

assert_json() {
    local json_str="$1"
    local expr="$2"
    local msg="$3"
    "${PYTHON_BIN}" - "${json_str}" "${expr}" "${msg}" <<'PYEOF'
import json, sys
data = json.loads(sys.argv[1])
if not eval(sys.argv[2], {"__builtins__": {"bool": bool, "len": len}}, {"r": data}):
    sys.stderr.write(f"ASSERTION FAILED: {sys.argv[3]}\nJSON: {data}\n")
    sys.exit(1)
PYEOF
}

expect_failure() {
    local expected="$1"
    shift
    local out=""
    if out="$(run_resolve "$@" 2>&1)"; then
        echo "FAIL: expected failure containing '${expected}', but succeeded: ${out}" >&2
        exit 1
    fi
    if [[ "${out}" != *"${expected}"* ]]; then
        echo "FAIL: expected failure containing '${expected}', got: ${out}" >&2
        exit 1
    fi
}

pass_case() {
    PASSED=$((PASSED + 1))
    echo "PASS $1"
}

# 1. Relocated helper; explicit Wiki-only root without config/toolbox
out="$(run_resolve --knowledge-root "${KNOWLEDGE_ROOT}")"
assert_json "${out}" "r['knowledge_root'] == '${KNOWLEDGE_ROOT}' and r['wiki_available'] is True" "Wrong knowledge root."
assert_json "${out}" "r['source_available'] is False and r['toolbox_available'] is False and r['source_version'] == 'unknown'" "Optional resources incorrectly reported."
pass_case "relocated helper; explicit Wiki-only root without config/toolbox"

# 2. Separate navigation root supports new and mixed layouts
SEP_ROOT="${TMP_ROOT}/separate navigation"
mkdir -p "${SEP_ROOT}/wiki" "${SEP_ROOT}/index"
printf '# Navigation\n' > "${SEP_ROOT}/index/index.md"
out="$(run_resolve --knowledge-root "${SEP_ROOT}")"
assert_json "${out}" "r['wiki_available'] is True and r['wiki_root'] == '${SEP_ROOT}/wiki'" "Separate navigation root not recognized."
printf '# Legacy navigation\n' > "${SEP_ROOT}/wiki/legacy-leaf.md"
out="$(run_resolve --knowledge-root "${SEP_ROOT}")"
assert_json "${out}" "r['wiki_available'] is True and r['wiki_root'] == '${SEP_ROOT}/wiki'" "Mixed layout not recognized."
pass_case "separate navigation root supports new and mixed layouts"

# 3. Missing required root gives a focused error
expect_failure "Specify an absolute KnowledgeRoot"
pass_case "missing required root gives a focused error"

# 4. Configuration supplies actual knowledge/toolbox paths without modifying config
TOOLBOX="${TMP_ROOT}/independent toolbox"
mkdir -p "${TOOLBOX}/scripts/tools"
cat > "${CONFIG_PATH}" <<EOF
{"knowledge_root": "${KNOWLEDGE_ROOT}", "toolbox_root": "${TOOLBOX}", "preserved": "keep"}
EOF
before_cfg="$(cksum "${CONFIG_PATH}")"
out="$(run_resolve --config-path "${CONFIG_PATH}")"
assert_json "${out}" "r['wiki_available'] is True and r['toolbox_available'] is True and r['toolbox_root'] == '${TOOLBOX}'" "Configuration was not used."
after_cfg="$(cksum "${CONFIG_PATH}")"
[[ "${before_cfg}" == "${after_cfg}" ]] || { echo "Config changed during resolution" >&2; exit 1; }
pass_case "configuration supplies actual knowledge/toolbox paths"

# 5. Malformed config reported; explicit root bypasses it
printf '{ invalid' > "${CONFIG_PATH}"
expect_failure "Cannot read path configuration" --config-path "${CONFIG_PATH}"
out="$(run_resolve --knowledge-root "${KNOWLEDGE_ROOT}" --config-path "${CONFIG_PATH}")"
assert_json "${out}" "r['wiki_available'] is True" "Explicit path did not bypass malformed config."
pass_case "malformed config reported; explicit root bypasses it"

# 6. Non-object and non-string required configuration are rejected
for val in '[]' 'null' '{"knowledge_root":42}' '{"knowledge_root":false}'; do
    printf '%s' "${val}" > "${CONFIG_PATH}"
    expect_failure "Cannot read path configuration" --config-path "${CONFIG_PATH}"
done
pass_case "non-object and non-string required configuration are rejected"

# 7. Relative root rejected
expect_failure "Specify an absolute KnowledgeRoot" --knowledge-root "relative/path"
pass_case "relative root cannot depend on working directory"

# 8. Wrong root rejected; explicit bootstrap permits it without writes
EMPTY_ROOT="${TMP_ROOT}/empty knowledge"
mkdir -p "${EMPTY_ROOT}"
expect_failure "must contain index/index.md or wiki/index.md" --knowledge-root "${EMPTY_ROOT}"
out="$(run_resolve --knowledge-root "${EMPTY_ROOT}" --allow-uninitialized)"
assert_json "${out}" "r['knowledge_exists'] is True and r['wiki_available'] is False" "Empty root state incorrect."
[[ -z "$(ls -A "${EMPTY_ROOT}")" ]] || { echo "Resolver initialized files" >&2; exit 1; }
pass_case "wrong root rejected; explicit bootstrap permits it without writes"

# 9. Bootstrap permits nonexistent destination without creating it
NEW_ROOT="${TMP_ROOT}/not created"
out="$(run_resolve --knowledge-root "${NEW_ROOT}" --allow-uninitialized)"
assert_json "${out}" "r['knowledge_exists'] is False" "Nonexistent root state incorrect."
[[ ! -e "${NEW_ROOT}" ]] || { echo "Resolver created destination" >&2; exit 1; }
pass_case "bootstrap permits nonexistent destination without creating it"

# 10. File cannot masquerade as a knowledge directory
FILE_ROOT="${TMP_ROOT}/a-file"
printf 'preserve\n' > "${FILE_ROOT}"
expect_failure "must be a directory" --knowledge-root "${FILE_ROOT}" --allow-uninitialized
pass_case "file cannot masquerade as a knowledge directory"

# 11. Invalid optional toolbox does not block Wiki use
for val in '"relative/toolbox"' '42' 'false'; do
    printf '{"knowledge_root":"%s","toolbox_root":%s}' "${KNOWLEDGE_ROOT}" "${val}" > "${CONFIG_PATH}"
    out="$(run_resolve --config-path "${CONFIG_PATH}")"
    assert_json "${out}" "r['wiki_available'] is True and r['toolbox_available'] is False and bool(r['toolbox_warning'])" "Invalid toolbox should warn without blocking."
done
pass_case "invalid optional toolbox does not block Wiki use"

# 12. Valid source snapshot and explicit history source root
SRC_DIR="${KNOWLEDGE_ROOT}/raw/current/scripts"
mkdir -p "${SRC_DIR}/components" "${SRC_DIR}/prefabs"
touch "${SRC_DIR}/class.lua" "${SRC_DIR}/entityscript.lua"
printf '26797476\n' > "${KNOWLEDGE_ROOT}/raw/current/BUILD.txt"
out="$(run_resolve --knowledge-root "${KNOWLEDGE_ROOT}")"
assert_json "${out}" "r['source_available'] is True and r['build_available'] is True and r['source_version'] == 'steam-buildid:26797476'" "Current snapshot not detected."

HIST_DIR="${TMP_ROOT}/archive/old-build/scripts"
mkdir -p "${HIST_DIR}/components" "${HIST_DIR}/prefabs"
touch "${HIST_DIR}/class.lua" "${HIST_DIR}/entityscript.lua"
printf 'custom:v1\n' > "${TMP_ROOT}/archive/old-build/BUILD.txt"
out="$(run_resolve --knowledge-root "${KNOWLEDGE_ROOT}" --source-root "${HIST_DIR}")"
assert_json "${out}" "r['source_available'] is True and r['source_root'] == '${HIST_DIR}' and r['source_version'] == 'custom:v1'" "Explicit SourceRoot not respected."
pass_case "valid source snapshot and explicit history source root"

echo "ALL ${PASSED} CASES PASSED"
