#!/usr/bin/env bash
# scripts/setup_raw.sh
# Extract DST scripts from Steam installation into raw/current/ on macOS / Linux.
# Idempotent preparation with staging, layout verification, and preserved archives.
# Compatible with Bash 3.2+ (macOS default) and Linux bash.

set -euo pipefail

KNOWLEDGE_ROOT=""
STEAM_PATH=""
GAME_PATH=""
FORCE=0
VERBOSE=0

usage() {
    cat <<'EOF'
Usage: setup_raw.sh --knowledge-root <abs-path> [options]
  --knowledge-root <abs-path>   Knowledge repository root (required, absolute)
  --steam-path <abs-path>       Explicit Steam root directory
  --game-path <abs-path>        Explicit Don't Starve Together install directory
  --force                       Re-extract even if Build ID is unchanged (archives previous)
  -v, --verbose                 Print verbose diagnostic messages
  -h, --help                    Show this help message
EOF
}

log_verbose() {
    if [[ "${VERBOSE}" -eq 1 ]]; then
        echo "[Verbose] $*"
    fi
}

die() {
    echo "Error: $*" >&2
    exit 1
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --knowledge-root)
            [[ $# -ge 2 ]] || die "Missing value for $1"
            KNOWLEDGE_ROOT="$2"
            shift 2
            ;;
        --steam-path)
            [[ $# -ge 2 ]] || die "Missing value for $1"
            STEAM_PATH="$2"
            shift 2
            ;;
        --game-path)
            [[ $# -ge 2 ]] || die "Missing value for $1"
            GAME_PATH="$2"
            shift 2
            ;;
        --force)
            FORCE=1
            shift
            ;;
        -v|--verbose)
            VERBOSE=1
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            die "Unknown option: $1"
            ;;
    esac
done

trim_ws() {
    local s="$1"
    s="${s#"${s%%[![:space:]]*}"}"
    s="${s%"${s##*[![:space:]]}"}"
    printf '%s' "$s"
}

is_abs_path() {
    case "$1" in
        /*) return 0 ;;
        *)  return 1 ;;
    esac
}

normalize_dir() {
    (cd "$1" 2>/dev/null && pwd -P)
}

# Validate KnowledgeRoot
KNOWLEDGE_ROOT="$(trim_ws "${KNOWLEDGE_ROOT}")"
is_abs_path "${KNOWLEDGE_ROOT}" || die "KnowledgeRoot must be absolute."
[[ -d "${KNOWLEDGE_ROOT}" ]] || die "KnowledgeRoot must exist."
PROJECT_ROOT="$(normalize_dir "${KNOWLEDGE_ROOT}")"

RAW_ROOT="${PROJECT_ROOT}/raw"
RAW_CURRENT="${RAW_ROOT}/current"
RAW_ARCHIVE="${RAW_ROOT}/archive"

log_verbose "Project root: ${PROJECT_ROOT}"
log_verbose "Target path: ${RAW_CURRENT}"

assert_raw_target() {
    local target="$1"
    case "${target}" in
        "${RAW_ROOT}"/*)
            case "${target}" in
                */../*|*/..) die "Filesystem target must remain within raw: ${target}" ;;
            esac
            return 0
            ;;
        *)
            die "Filesystem target must remain within raw: ${target}"
            ;;
    esac
}

find_steam_path() {
    local candidates=(
        "${HOME}/Library/Application Support/Steam"
        "${HOME}/.local/share/Steam"
        "${HOME}/.steam/steam"
        "${HOME}/.steam/debian-installation"
        "${HOME}/.var/app/com.valvesoftware.Steam/.local/share/Steam"
    )
    local c
    for c in "${candidates[@]}"; do
        if [[ -d "${c}" ]]; then
            printf '%s\n' "${c}"
            return 0
        fi
    done
    return 1
}

get_steam_libraries() {
    local steam_root="$1"
    local vdf="${steam_root}/steamapps/libraryfolders.vdf"
    printf '%s\n' "${steam_root}"
    if [[ -f "${vdf}" ]]; then
        local line path
        while IFS= read -r line || [[ -n "${line}" ]]; do
            if [[ "${line}" =~ \"path\"[[:space:]]+\"([^\"]+)\" ]]; then
                path="${BASH_REMATCH[1]}"
                path="${path//\\\\/\\}"
                if [[ -d "${path}" ]]; then
                    printf '%s\n' "${path}"
                fi
            fi
        done < "${vdf}"
    fi
}

find_dst_game() {
    local steam_root="$1"
    local lib candidate
    while IFS= read -r lib; do
        [[ -n "${lib}" ]] || continue
        candidate="${lib}/steamapps/common/Don't Starve Together"
        if [[ -d "${candidate}" ]]; then
            printf '%s\n' "${candidate}"
            return 0
        fi
    done < <(get_steam_libraries "${steam_root}" | awk '!seen[$0]++')
    return 1
}

get_build_id() {
    local lib_root="$1"
    local app_id="${2:-322330}"
    local acf="${lib_root}/steamapps/appmanifest_${app_id}.acf"
    if [[ -f "${acf}" ]]; then
        local line
        while IFS= read -r line || [[ -n "${line}" ]]; do
            if [[ "${line}" =~ \"buildid\"[[:space:]]+\"([0-9]+)\" ]]; then
                printf '%s\n' "${BASH_REMATCH[1]}"
                return 0
            fi
        done < "${acf}"
    fi
    return 1
}

find_scripts_zip() {
    local game_root="$1"
    local candidates=(
        "${game_root}/dontstarve_steam.app/Contents/data/databundles/scripts.zip"
        "${game_root}/dontstarve_steam.app/Contents/data/scripts.zip"
        "${game_root}/data/databundles/scripts.zip"
        "${game_root}/data/scripts.zip"
    )
    local c
    for c in "${candidates[@]}"; do
        if [[ -f "${c}" ]]; then
            printf '%s\n' "${c}"
            return 0
        fi
    done
    return 1
}

test_scripts_layout() {
    local snap_root="$1"
    local scripts_dir="${snap_root}/scripts"
    [[ -f "${scripts_dir}/class.lua" ]] || return 1
    [[ -f "${scripts_dir}/entityscript.lua" ]] || return 1
    [[ -d "${scripts_dir}/components" ]] || return 1
    [[ -d "${scripts_dir}/prefabs" ]] || return 1
    local comp_hit pref_hit
    comp_hit="$(find "${scripts_dir}/components" -maxdepth 1 -type f -name '*.lua' -print -quit 2>/dev/null || true)"
    pref_hit="$(find "${scripts_dir}/prefabs" -maxdepth 1 -type f -name '*.lua' -print -quit 2>/dev/null || true)"
    [[ -n "${comp_hit}" && -n "${pref_hit}" ]]
}

random_hex() {
    if command -v uuidgen >/dev/null 2>&1; then
        uuidgen | tr -d '-' | tr '[:upper:]' '[:lower:]'
    else
        printf '%s-%s-%s\n' "$$" "$(date +%s)" "${RANDOM}"
    fi
}

get_archive_target() {
    local build="$1"
    local label="unidentified"
    if [[ "${build}" =~ ^([0-9]+|unknown)$ ]]; then
        label="${build}"
    fi
    local target="${RAW_ARCHIVE}/build-${label}"
    while [[ -e "${target}" ]]; do
        local suffix
        suffix="$(date +%Y%m%d-%H%M%S)-$(random_hex)"
        target="${RAW_ARCHIVE}/build-${label}-${suffix}"
    done
    assert_raw_target "${target}"
    printf '%s\n' "${target}"
}

extract_zip() {
    local zip_path="$1"
    local dest_dir="$2"
    if command -v unzip >/dev/null 2>&1; then
        unzip -oq "${zip_path}" -d "${dest_dir}"
    else
        local pybin
        pybin="$(command -v python3 || command -v python || true)"
        [[ -n "${pybin}" ]] || die "Neither unzip nor python3 is available to extract scripts.zip."
        "${pybin}" -m zipfile -e "${zip_path}" "${dest_dir}"
    fi
}

# 1. Locate game directory
if [[ -z "${GAME_PATH}" ]]; then
    if [[ -z "${STEAM_PATH}" ]]; then
        STEAM_PATH="$(find_steam_path || true)"
        [[ -n "${STEAM_PATH}" ]] || die "Steam not found. Please specify with --steam-path."
    fi
    STEAM_PATH="$(trim_ws "${STEAM_PATH}")"
    is_abs_path "${STEAM_PATH}" || die "SteamPath must be absolute."
    [[ -d "${STEAM_PATH}" ]] || die "Steam path not found: ${STEAM_PATH}"
    STEAM_PATH="$(normalize_dir "${STEAM_PATH}")"
    log_verbose "Steam root: ${STEAM_PATH}"
    GAME_PATH="$(find_dst_game "${STEAM_PATH}" || true)"
    [[ -n "${GAME_PATH}" ]] || die "DST not found. Please specify with --game-path."
fi

GAME_PATH="$(trim_ws "${GAME_PATH}")"
is_abs_path "${GAME_PATH}" || die "GamePath must be absolute."
[[ -d "${GAME_PATH}" ]] || die "Game path not found: ${GAME_PATH}"
GAME_PATH="$(normalize_dir "${GAME_PATH}")"
log_verbose "Game path: ${GAME_PATH}"

# 2. Get installed build ID
NEW_BUILD=""
lib_root="$(dirname "$(dirname "$(dirname "${GAME_PATH}")")")"
NEW_BUILD="$(get_build_id "${lib_root}" || true)"
if [[ -z "${NEW_BUILD}" ]]; then
    p="${GAME_PATH}"
    while [[ -n "${p}" && "${p}" != "/" && ! -d "${p}/steamapps" ]]; do
        p="$(dirname "${p}")"
    done
    if [[ -d "${p}/steamapps" ]]; then
        NEW_BUILD="$(get_build_id "${p}" || true)"
    fi
fi
if [[ -z "${NEW_BUILD}" ]]; then
    NEW_BUILD="unknown"
fi
log_verbose "Installed game build: ${NEW_BUILD}"

# 3. Read existing local build ID
EXISTING_BUILD=""
if [[ -f "${RAW_CURRENT}/BUILD.txt" ]]; then
    EXISTING_BUILD="$(trim_ws "$(cat "${RAW_CURRENT}/BUILD.txt" 2>/dev/null || true)")"
    log_verbose "Existing local build: ${EXISTING_BUILD}"
else
    log_verbose "No existing local build found."
fi

# 4. Core idempotency check
if [[ "${EXISTING_BUILD}" == "${NEW_BUILD}" && "${NEW_BUILD}" != "unknown" && "${FORCE}" -eq 0 ]] && test_scripts_layout "${RAW_CURRENT}"; then
    echo "[Skip] Build ID (${NEW_BUILD}) has not changed. Skipping extraction."
    log_verbose "Use --force to force re-extraction."
    exit 0
fi

# 5. Locate scripts.zip before modifying any existing snapshot
SCRIPTS_ZIP="$(find_scripts_zip "${GAME_PATH}" || true)"
[[ -n "${SCRIPTS_ZIP}" ]] || die "scripts.zip not found in ${GAME_PATH}."
echo "[Zip] Found: ${SCRIPTS_ZIP}"

# 6. Extract and validate into a temporary staging directory first
STAGING="${RAW_ROOT}/.setup-$(random_hex)"
ARCHIVE_TARGET=""
assert_raw_target "${STAGING}"
assert_raw_target "${RAW_CURRENT}"
assert_raw_target "${RAW_ARCHIVE}"

cleanup() {
    if [[ -n "${STAGING}" && -e "${STAGING}" ]]; then
        assert_raw_target "${STAGING}"
        rm -rf "${STAGING}"
    fi
}
trap cleanup EXIT

mkdir -p "${STAGING}"
echo "[Extract] Preparing a temporary snapshot ..."
extract_zip "${SCRIPTS_ZIP}" "${STAGING}"
test_scripts_layout "${STAGING}" || die "Extracted archive does not contain the expected scripts layout."
printf '%s\n' "${NEW_BUILD}" > "${STAGING}/BUILD.txt"

# 7. Preserve previous snapshot and atomically switch
if [[ -e "${RAW_CURRENT}" ]]; then
    mkdir -p "${RAW_ARCHIVE}"
    ARCHIVE_TARGET="$(get_archive_target "${EXISTING_BUILD}")"
    echo "[Archive] Preserving previous snapshot -> ${ARCHIVE_TARGET}"
    mv "${RAW_CURRENT}" "${ARCHIVE_TARGET}"
fi

if ! mv "${STAGING}" "${RAW_CURRENT}"; then
    if [[ -n "${ARCHIVE_TARGET}" && ! -e "${RAW_CURRENT}" && -e "${ARCHIVE_TARGET}" ]]; then
        assert_raw_target "${ARCHIVE_TARGET}"
        mv "${ARCHIVE_TARGET}" "${RAW_CURRENT}" || true
    fi
    die "Failed to move staged snapshot into ${RAW_CURRENT}."
fi

echo "[Build] ID: ${NEW_BUILD}"
LUA_COUNT="$(find "${RAW_CURRENT}/scripts" -type f -name '*.lua' | wc -l | tr -d ' ')"
echo "[Done] Extracted ${LUA_COUNT} .lua files."
