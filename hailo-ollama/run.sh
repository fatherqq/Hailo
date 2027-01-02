#!/bin/bash
set -e

CONFIG_PATH=/data/options.json
EXPECTED_VERSION="5.5.0"

# Read HA config
KEEP_ALIVE=$(jq -r '.keep_alive // "300m"' "$CONFIG_PATH" 2>/dev/null || echo "300m")
AUTO_DOWNLOAD=$(jq -r '.auto_download_model // false' "$CONFIG_PATH" 2>/dev/null || echo "false")
VDEVICE_GROUP_ID=$(jq -r '.vdevice_group_id // "HAILO_SHARED"' "$CONFIG_PATH" 2>/dev/null || echo "HAILO_SHARED")

export OLLAMA_KEEP_ALIVE="$KEEP_ALIVE"
export AUTO_DOWNLOAD_MODEL="$AUTO_DOWNLOAD"

INSTALLED_HAILORT="$(dpkg-query -W -f='${Version}' hailort 2>/dev/null || echo unknown)"
INSTALLED_OLLAMA="$(dpkg-query -W -f='${Version}' hailo-gen-ai-model-zoo 2>/dev/null || echo unknown)"

echo "=========================================="
echo " Hailo LLM Add-on (hailo-ollama $EXPECTED_VERSION)"
echo "=========================================="
echo "HailoRT version:   $INSTALLED_HAILORT"
echo "hailo-ollama ver:  $INSTALLED_OLLAMA"
echo "Keep Alive:        $KEEP_ALIVE"
echo "Auto-download:     $AUTO_DOWNLOAD"
echo "VDevice group:     $VDEVICE_GROUP_ID"
echo "Model library:     ${HAILO_OLLAMA_LIBRARY_HOST:-dev-public.hailo.ai:443}"
echo "Service port:      8000 (hailo-ollama port)"
echo "=========================================="

echo ""
echo "=== Start device status ==="
echo "Date: $(date)"
echo "Devices:"
ls -l /dev/hailo* /dev/h1x* 2>/dev/null || echo "  Detect no hailo/h1x device"
echo "HailoRT scan:"
which hailortcli && hailortcli scan 2>&1 || echo "  hailortcli unavailable"
# ----------------------------------------------------------------------------
# Persistent model core settings
# ----------------------------------------------------------------------------
export XDG_DATA_HOME=/media/hailo
MEDIA_BASE=/media/hailo
BLOB_DIR="$XDG_DATA_HOME/hailo-ollama/models/blob"
MANIFEST_DIR="$MEDIA_BASE/hailo-ollama/models/manifests"

mkdir -p "$BLOB_DIR" "$MANIFEST_DIR"
chmod -R 755 "$MEDIA_BASE/hailo-ollama" 2>/dev/null || true

# 1. Rebuild the persistent manifest directory from the installed hailo-ollama 5.5.0 package on
#    every start. 5.5.0 parses every file below this directory as JSON at startup and requires
#    the new "hef_filename" manifest format (5.2.x used "hef_h10h"). Purging first removes
#    stale/renamed models (deepseek_r1 -> deepseek-r1, new gemma4/qwen3) and any truncated
#    manifest.json left by an interrupted copy, which would otherwise abort server startup.
if [ -d "$MANIFEST_DIR" ]; then
  find "$MANIFEST_DIR" -mindepth 1 -delete 2>/dev/null || \
    rm -rf "${MANIFEST_DIR:?}"/* "${MANIFEST_DIR:?}"/.[!.]* 2>/dev/null || true
fi
if [ -d /usr/share/hailo-ollama/models/manifests ]; then
  if ! cp -a /usr/share/hailo-ollama/models/manifests/. "$MANIFEST_DIR"/; then
    echo "ERROR: failed to sync model manifests into $MANIFEST_DIR"
    exit 1
  fi
fi

MANIFEST_COUNT=0
for manifest in "$MANIFEST_DIR"/*/*/manifest.json; do
  [ -f "$manifest" ] || continue
  if ! jq -e '(.hef_filename | type == "string") and (.hef_filename | length > 0)' "$manifest" >/dev/null 2>&1; then
    echo "ERROR: incompatible model manifest: $manifest (missing hef_filename)"
    echo "       hailo-ollama $EXPECTED_VERSION requires 5.5.0-format manifests."
    exit 1
  fi
  MANIFEST_COUNT=$((MANIFEST_COUNT + 1))
done
if [ "$MANIFEST_COUNT" -eq 0 ]; then
  echo "ERROR: no model manifests found under /usr/share/hailo-ollama/models/manifests."
  echo "       Please ensure the hailo_gen_ai_model_zoo $EXPECTED_VERSION package is installed."
  exit 1
fi
echo "[Persistence] Synced $MANIFEST_COUNT model manifests (hailo-ollama $EXPECTED_VERSION format)."

# 2. Migrate the model blob cache from the 5.2.x layout.
#    5.2.x stored HEFs as blob/sha256_<digest>; 5.5.0 stores blob/<hef_filename> plus a
#    <hef_filename>.version marker. Legacy blobs are never reused by 5.5.0, so drop them
#    (and interrupted *.tmp downloads) to free space; models are re-downloaded on demand.
LEGACY_COUNT=$(find "$BLOB_DIR" -maxdepth 1 -type f \( -name 'sha256_*' -o -name '*.tmp' \) 2>/dev/null | wc -l | tr -d ' ')
if [ "$LEGACY_COUNT" -gt 0 ]; then
  LEGACY_MB=$(find "$BLOB_DIR" -maxdepth 1 -type f \( -name 'sha256_*' -o -name '*.tmp' \) -printf '%s\n' 2>/dev/null | awk '{s+=$1} END {printf "%.1f", s/1048576}')
  find "$BLOB_DIR" -maxdepth 1 -type f \( -name 'sha256_*' -o -name '*.tmp' \) -delete 2>/dev/null || true
  echo "[Migration] Removed $LEGACY_COUNT legacy 5.2 blob file(s) (~${LEGACY_MB:-0} MB); 5.5.0 re-downloads models on demand."
fi

# Created a symlink for legacy path compatibility.
mkdir -p /root/.ollama
ln -sfn "$MEDIA_BASE/hailo-ollama/models" /root/.ollama/models 2>/dev/null || true
chmod -R a+w "$BLOB_DIR" 2>/dev/null || true

echo "=== PERSISTENCE_PATH ==="
echo "XDG_DATA_HOME = $XDG_DATA_HOME"
echo "HEF model directory:   $BLOB_DIR"
echo "Model manifests:       $MANIFEST_DIR ($MANIFEST_COUNT models)"
echo "=========================================="

# Fix Hailo device permissions.
for dev in /dev/hailo* /dev/h1x*; do
  if [ -e "$dev" ]; then
    chmod 666 "$dev" 2>/dev/null || true
    echo "Permissions set 666: $dev"
  fi
done
udevadm trigger --subsystem-match=char 2>/dev/null || true

# Device availability pre-check
if [ -e /dev/hailo0 ] || [ -e /dev/h1x-0 ]; then
    echo "✓ Detected Hailo device node (/dev/hailo0 or /dev/h1x-0)"
else
    echo "⚠ Warning: neither /dev/hailo0 nor /dev/h1x-0 detected."
fi

# Check if the binary exists and its shared libraries resolve (libhailort.so.5.5.0, libusb-1.0.so.0, ...).
if ! command -v hailo-ollama >/dev/null 2>&1; then
    echo "ERROR: hailo-ollama executable not found."
    echo "Please ensure the hailo_gen_ai_model_zoo $EXPECTED_VERSION package is properly installed."
    exit 1
fi
if ldd "$(command -v hailo-ollama)" 2>/dev/null | grep -q 'not found'; then
    echo "ERROR: hailo-ollama is missing shared libraries:"
    ldd "$(command -v hailo-ollama)" 2>/dev/null | grep 'not found' || true
    exit 1
fi

# ----------------------------------------------------------------------------
# Start hailo-ollama core service (native port 8000)
# ----------------------------------------------------------------------------
# 5.5.0 reads the listen address from OLLAMA_HOST ("host:port" form; the old
# /etc/xdg/hailo-ollama/hailo-ollama.json config file was removed in 5.3.0),
# the shared VDevice group from HAILO_OLLAMA_VDEVICE_GROUP_ID and the optional
# model library override from HAILO_OLLAMA_LIBRARY_HOST (defaults to
# dev-public.hailo.ai:443).
export OLLAMA_HOST=0.0.0.0:8000
export HAILO_OLLAMA_VDEVICE_GROUP_ID="$VDEVICE_GROUP_ID"
export HAILO_VDEVICE_GROUP_ID="$VDEVICE_GROUP_ID"

echo "Starting hailo-ollama service, listening on $OLLAMA_HOST ..."

env XDG_DATA_HOME="$XDG_DATA_HOME" \
  OLLAMA_HOST="$OLLAMA_HOST" \
  HAILO_OLLAMA_VDEVICE_GROUP_ID="$HAILO_OLLAMA_VDEVICE_GROUP_ID" \
  HAILO_VDEVICE_GROUP_ID="$HAILO_VDEVICE_GROUP_ID" \
  hailo-ollama &

HAILO_PID=$!
echo "hailo-ollama process PID: $HAILO_PID"

trap 'echo "Stopping hailo-ollama (pid $HAILO_PID)"; kill $HAILO_PID 2>/dev/null || true; wait $HAILO_PID 2>/dev/null || true' EXIT INT TERM

# Wait for service to be ready
echo "Waiting for service initialization..."
READY=0
for i in $(seq 1 45); do
    if ! kill -0 "$HAILO_PID" 2>/dev/null; then
        echo "ERROR: hailo-ollama exited during startup, see the log above."
        wait "$HAILO_PID" || true
        exit 1
    fi
    if curl -sf http://127.0.0.1:8000/api/tags >/dev/null 2>&1 || \
       curl -sf http://127.0.0.1:8000/hailo/v1/list >/dev/null 2>&1; then
        echo "✓ hailo-ollama service started successfully (pid $HAILO_PID)"
        READY=1
        break
    fi
    sleep 1
done

if [ "$READY" -ne 1 ]; then
    echo "⚠ Service did not become ready within 45 seconds, startup failed"
    exit 1
fi

echo "=========================================="
echo "  Service is running, API address: http://localhost:8000"
echo "=========================================="

wait $HAILO_PID
