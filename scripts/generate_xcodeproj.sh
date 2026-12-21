#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

PRO_OVERLAY="${CORRAL_PRO_OVERLAY_DIR:-$HOME/.config/corral/release/apple-pro}"
REQUIRED_PROJECT_PLUGINS=(CorralVoicePlugin CorralAccountPlugin)
REQUIRED_BINARY_SYMBOLS=(CorralVoicePluginAdapter CorralAccountPluginAdapter)

usage() {
  cat <<'EOF'
Usage:
  scripts/generate_xcodeproj.sh [--open-source]
  scripts/generate_xcodeproj.sh --verify-app <path/to/Corral.app>

Generates Corral.xcodeproj using the private Pro overlay when available
($HOME/.config/corral/release/apple-pro/project.pro.yml) unless --open-source
or CORRAL_OPEN_SOURCE_ONLY=1 is set. Also verifies built app bundles retain
the Pro plugin adapters.
EOF
}

pro_overlay_active() {
  [[ -z "${CORRAL_OPEN_SOURCE_ONLY:-}" && -f "${PRO_OVERLAY}/project.pro.yml" ]]
}

verify_app() {
  local app="${1:-}"
  if [[ -z "$app" ]]; then
    echo "error: --verify-app requires a path to Corral.app" >&2
    exit 2
  fi
  if ! pro_overlay_active; then
    exit 0
  fi
  local bin=""
  if [[ -f "${app}/Contents/MacOS/Corral" ]]; then
    bin="${app}/Contents/MacOS/Corral"
  elif [[ -f "${app}/Corral" ]]; then
    bin="${app}/Corral"
  else
    echo "error: Corral executable not found inside ${app}" >&2
    exit 1
  fi

  local missing=()
  local sym
  local extracted
  extracted="$(strings "$bin")"
  for sym in "${REQUIRED_BINARY_SYMBOLS[@]}"; do
    if ! grep -Fq "$sym" <<<"$extracted"; then
      missing+=("$sym")
    fi
  done
  if [[ "${#missing[@]}" -gt 0 ]]; then
    echo "error: ${app} is missing Pro plugin adapter(s): ${missing[*]}." >&2
    echo "error: The Pro overlay (${PRO_OVERLAY}/project.pro.yml) was likely omitted when generating Corral.xcodeproj." >&2
    echo "error: Regenerate with scripts/generate_xcodeproj.sh and rebuild (or set CORRAL_OPEN_SOURCE_ONLY=1 for an open-source build)." >&2
    exit 1
  fi
}

_GEN_BACKUP_DIR=""
_GEN_STAGED_PRO=0

cleanup_generate_project() {
  if [[ "${_GEN_STAGED_PRO:-0}" -eq 1 && -f "${ROOT}/project.pro.yml" ]]; then
    rm -f "${ROOT}/project.pro.yml"
  fi
  if [[ -n "${_GEN_BACKUP_DIR:-}" && -d "${_GEN_BACKUP_DIR}" ]]; then
    local rel
    for rel in iOS/Info.plist macOS/Info.plist macOS/Store-Info.plist; do
      if [[ -f "${_GEN_BACKUP_DIR}/${rel}" ]]; then
        cp "${_GEN_BACKUP_DIR}/${rel}" "${ROOT}/${rel}"
      fi
    done
    rm -rf "${_GEN_BACKUP_DIR}"
  fi
  _GEN_STAGED_PRO=0
  _GEN_BACKUP_DIR=""
}

generate_project() {
  local force_open_source="${1:-0}"
  local spec="${XCODEGEN_SPEC:-}"
  local pbxproj="${ROOT}/Corral.xcodeproj/project.pbxproj"

  if [[ -n "$spec" ]]; then
    xcodegen generate --spec "$spec"
    return 0
  fi

  if [[ "$force_open_source" -eq 1 ]] || ! pro_overlay_active; then
    xcodegen generate --spec project.yml
    return 0
  fi

  _GEN_BACKUP_DIR="$(mktemp -d)"
  trap cleanup_generate_project EXIT

  local rel
  for rel in iOS/Info.plist macOS/Info.plist macOS/Store-Info.plist; do
    if [[ -f "${ROOT}/${rel}" ]]; then
      mkdir -p "${_GEN_BACKUP_DIR}/$(dirname "$rel")"
      cp "${ROOT}/${rel}" "${_GEN_BACKUP_DIR}/${rel}"
    fi
  done

  if [[ -d "${PRO_OVERLAY}/macOS" ]]; then
    mkdir -p "${ROOT}/macOS"
    cp -R "${PRO_OVERLAY}/macOS/." "${ROOT}/macOS/"
  fi

  cp "${PRO_OVERLAY}/project.pro.yml" "${ROOT}/project.pro.yml"
  _GEN_STAGED_PRO=1

  xcodegen generate --spec project.pro.yml

  if [[ ! -f "$pbxproj" ]]; then
    echo "error: xcodegen did not produce ${pbxproj}" >&2
    exit 1
  fi

  local plugin
  local missing=()
  for plugin in "${REQUIRED_PROJECT_PLUGINS[@]}"; do
    if ! grep -Fq "$plugin" "$pbxproj"; then
      missing+=("$plugin")
    fi
  done
  if [[ "${#missing[@]}" -gt 0 ]]; then
    echo "error: Generated ${pbxproj} is missing Pro plugin reference(s): ${missing[*]}" >&2
    exit 1
  fi
}

case "${1:-}" in
  "")
    generate_project 0
    ;;
  --open-source)
    generate_project 1
    ;;
  --verify-app)
    shift
    verify_app "${1:-}"
    ;;
  -h|--help)
    usage
    ;;
  *)
    echo "error: unknown argument: $1" >&2
    usage >&2
    exit 2
    ;;
esac
