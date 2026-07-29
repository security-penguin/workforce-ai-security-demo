#!/usr/bin/env bash
# build-payload-iso.sh — assemble the demo payload ISO attached to the Workforce-AI-Security VM.
#
# Called by main.tf's null_resource via local-exec (runs inside the toolbox container, which carries
# genisoimage). Stages the committed Playwright payload + the operator-supplied Check Point installer
# (gitignored files/) + a small demo-config.json (so the committed Setup.ps1 knows the installer name
# and silent switches without being templated), then builds an ISO labelled CPDEMO that Setup.ps1
# finds by volume label.
#
# Args:
#   $1 = stack module dir (path.module)
#   $2 = output ISO path
#   $3 = cp_installer_filename ("" = none)
#   $4 = cp_installer_silent_args ("")
set -euo pipefail

MODULE_DIR="$1"
OUT_ISO="$2"
CP_INSTALLER="${3:-}"
CP_SILENT_ARGS="${4:-}"
CP_CREATE_MSI="${5:-false}"

STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT

# Committed, non-secret payload (Playwright project, prompt library, Setup.ps1, README).
cp -R "$MODULE_DIR/payload/." "$STAGE/"

# Operator-supplied CP installer (gitignored). Copy under checkpoint/ if present.
if [ -n "$CP_INSTALLER" ]; then
  SRC="$MODULE_DIR/files/$CP_INSTALLER"
  if [ ! -f "$SRC" ]; then
    echo "ERROR: cp_installer_filename='$CP_INSTALLER' set but $SRC not found. Drop the installer into files/ or clear the var." >&2
    exit 1
  fi
  mkdir -p "$STAGE/checkpoint"
  cp "$SRC" "$STAGE/checkpoint/$CP_INSTALLER"
fi

# demo-config.json — read by Setup.ps1 (keeps Setup.ps1 static/committed, config-driven).
cat > "$STAGE/demo-config.json" <<JSON
{
  "cp_installer_filename": "$CP_INSTALLER",
  "cp_installer_silent_args": "$CP_SILENT_ARGS",
  "cp_installer_create_msi": $CP_CREATE_MSI
}
JSON

mkdir -p "$(dirname "$OUT_ISO")"
# -J (Joliet) + -R (Rock Ridge) for Windows-readable long filenames; -V sets the volume label.
# genisoimage (Linux) and mkisofs (macOS/cdrtools) are interchangeable here; xorriso can also
# emulate mkisofs. Pick whichever is on PATH so `make LOCAL=1` works off a host too.
if command -v genisoimage >/dev/null 2>&1; then
  ISO_TOOL="genisoimage"
elif command -v mkisofs >/dev/null 2>&1; then
  ISO_TOOL="mkisofs"
elif command -v xorrisofs >/dev/null 2>&1; then
  ISO_TOOL="xorrisofs"
else
  echo "ERROR: need genisoimage, mkisofs or xorrisofs on PATH to build the payload ISO." >&2
  echo "       Install one (Debian: genisoimage / macOS: brew install cdrtools) or use the" >&2
  echo "       containerised path: make toolbox-build && make apply" >&2
  exit 1
fi
"$ISO_TOOL" -quiet -J -R -V CPDEMO -o "$OUT_ISO" "$STAGE"
echo "Built payload ISO: $OUT_ISO (installer: ${CP_INSTALLER:-<none>})"
