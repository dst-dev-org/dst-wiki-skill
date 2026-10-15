#!/usr/bin/env bash
# scripts/resolve_paths.sh
# Cross-platform POSIX (macOS / Linux) path resolver mirroring resolve_paths.ps1.
# Compatible with Bash 3.2+ (macOS default) and Linux bash.

set -euo pipefail

KNOWLEDGE_ROOT=""
TOOLBOX_ROOT=""
SOURCE_ROOT=""
CONFIG_PATH="${HOME}/.dst-wiki/config.json"
ALLOW_UNINITIALIZED=0

usage() {
    cat <<'EOF'
Usage: resolve_paths.sh [options]
  --knowledge-root <abs-path>   Explicit knowledge repository root
  --toolbox-root <abs-path>     Explicit optional dst-toolbox root
  --source-root <abs-path>      Explicit scripts/ directory (read-only override)
  --config-path <path>          Config file path (default: ~/.dst-wiki/config.json)
  --allow-uninitialized         Permit empty or nonexistent KnowledgeRoot
  -h, --help                    Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --knowledge-root)
            [[ $# -ge 2 ]] || { echo "Missing value for $1" >&2; exit 2; }
            KNOWLEDGE_ROOT="$2"
            shift 2
            ;;
        --toolbox-root)
            [[ $# -ge 2 ]] || { echo "Missing value for $1" >&2; exit 2; }
            TOOLBOX_ROOT="$2"
            shift 2
            ;;
        --source-root)
            [[ $# -ge 2 ]] || { echo "Missing value for $1" >&2; exit 2; }
            SOURCE_ROOT="$2"
            shift 2
            ;;
        --config-path)
            [[ $# -ge 2 ]] || { echo "Missing value for $1" >&2; exit 2; }
            CONFIG_PATH="$2"
            shift 2
            ;;
        --allow-uninitialized)
            ALLOW_UNINITIALIZED=1
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "Unknown option: $1" >&2
            exit 2
            ;;
    esac
done

PYTHON_BIN="$(command -v python3 || command -v python || true)"
if [[ -z "${PYTHON_BIN}" ]]; then
    echo "python3 is required to parse and emit JSON in resolve_paths.sh." >&2
    exit 1
fi

exec "${PYTHON_BIN}" - "${KNOWLEDGE_ROOT}" "${TOOLBOX_ROOT}" "${SOURCE_ROOT}" "${CONFIG_PATH}" "${ALLOW_UNINITIALIZED}" <<'PYEOF'
import json
import os
import re
import sys

knowledge_root, toolbox_root, source_root, config_path, allow_raw = sys.argv[1:6]
allow_uninitialized = allow_raw == "1"

def fail(msg):
    sys.stderr.write(msg + "\n")
    sys.exit(1)

def is_abs_path(value):
    if not value or not value.strip():
        return False
    return os.path.isabs(value)

config = None
if not knowledge_root and os.path.isfile(config_path):
    try:
        with open(config_path, "r", encoding="utf-8-sig") as fh:
            config = json.load(fh)
        if not isinstance(config, dict):
            raise ValueError("Expected a JSON object.")
        kr = config.get("knowledge_root")
        if kr is not None and not isinstance(kr, str):
            raise ValueError("knowledge_root must be a string.")
    except Exception as exc:
        fail(f"Cannot read path configuration at {config_path}: {exc}")

if not knowledge_root and config is not None:
    knowledge_root = config.get("knowledge_root") or ""

invalid_toolbox_config = False
if not toolbox_root and config is not None:
    tr = config.get("toolbox_root")
    if tr is not None and not isinstance(tr, str):
        invalid_toolbox_config = True
    elif tr:
        toolbox_root = tr

if not is_abs_path(knowledge_root):
    fail("Specify an absolute KnowledgeRoot or configure knowledge_root in ~/.dst-wiki/config.json.")

resolved_knowledge = os.path.abspath(knowledge_root)
knowledge_exists = os.path.isdir(resolved_knowledge)
if os.path.exists(resolved_knowledge) and not knowledge_exists:
    fail(f"KnowledgeRoot must be a directory: {resolved_knowledge}")

wiki_available = (
    os.path.isfile(os.path.join(resolved_knowledge, "index", "index.md"))
    or os.path.isfile(os.path.join(resolved_knowledge, "wiki", "index.md"))
)
if not wiki_available and not allow_uninitialized:
    fail(f"Knowledge root must contain index/index.md or wiki/index.md: {resolved_knowledge}")

resolved_toolbox = None
toolbox_warning = None
if invalid_toolbox_config:
    toolbox_warning = "toolbox_root must be a string; optional toolbox disabled."
if toolbox_root:
    if is_abs_path(toolbox_root):
        resolved_toolbox = os.path.abspath(toolbox_root)
    else:
        toolbox_warning = "toolbox_root must be absolute; optional toolbox disabled."

toolbox_available = bool(
    resolved_toolbox and os.path.isdir(os.path.join(resolved_toolbox, "scripts", "tools"))
)
if resolved_toolbox and not toolbox_available:
    toolbox_warning = "Optional toolbox is unavailable at the configured path."

resolved_source = os.path.join(resolved_knowledge, "raw", "current", "scripts")
if source_root:
    if not is_abs_path(source_root):
        fail("SourceRoot must be an absolute scripts directory.")
    resolved_source = os.path.abspath(source_root)

build_file = os.path.join(os.path.dirname(resolved_source), "BUILD.txt")
source_directory_exists = os.path.isdir(resolved_source)
source_available = (
    source_directory_exists
    and os.path.isfile(os.path.join(resolved_source, "class.lua"))
    and os.path.isfile(os.path.join(resolved_source, "entityscript.lua"))
    and os.path.isdir(os.path.join(resolved_source, "components"))
    and os.path.isdir(os.path.join(resolved_source, "prefabs"))
)
build_available = os.path.isfile(build_file)
source_version = "unknown"
if build_available:
    with open(build_file, "r", encoding="utf-8-sig", errors="replace") as fh:
        recorded_build = fh.read().strip()
    if re.fullmatch(r"\d+", recorded_build):
        source_version = f"steam-buildid:{recorded_build}"
    elif recorded_build:
        source_version = recorded_build

result = {
    "knowledge_root": resolved_knowledge,
    "knowledge_exists": bool(knowledge_exists),
    "wiki_root": os.path.join(resolved_knowledge, "wiki"),
    "wiki_available": bool(wiki_available),
    "source_root": resolved_source,
    "build_file": build_file,
    "output_root": os.path.join(resolved_knowledge, "output"),
    "source_directory_exists": bool(source_directory_exists),
    "source_available": bool(source_available),
    "build_available": bool(build_available),
    "source_version": source_version,
    "toolbox_root": resolved_toolbox,
    "toolbox_available": bool(toolbox_available),
    "toolbox_warning": toolbox_warning,
}
print(json.dumps(result, ensure_ascii=False, separators=(",", ":")))
PYEOF
