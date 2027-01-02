#!/bin/bash
set -e

CONFIG_PATH=/data/options.json
EXPECTED_VERSION="5.5.0"

# Read HA config
KEEP_ALIVE=$(jq -r '.keep_alive // "300m"' "$CONFIG_PATH" 2>/dev/null || echo "300m")
AUTO_DOWNLOAD=$(jq -r '.auto_download_model // false' "$CONFIG_PATH" 2>/dev/null || echo "false")
VDEVICE_GROUP_ID=$(jq -r '.vdevice_group_id // "HAILO_SHARED"' "$CONFIG_PATH" 2>/dev/null || echo "HAILO_SHARED")
PRELOAD_MODEL=$(jq -r '.preload_model // "auto"' "$CONFIG_PATH" 2>/dev/null || echo "auto")
PRELOAD_KEEP_ALIVE=$(jq -r '.preload_keep_alive // -1' "$CONFIG_PATH" 2>/dev/null || echo "-1")
PRELOAD_REFRESH_INTERVAL=$(jq -r '.preload_refresh_interval // 240' "$CONFIG_PATH" 2>/dev/null || echo "240")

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
echo "Preload model:     $PRELOAD_MODEL (keep_alive=$PRELOAD_KEEP_ALIVE, refresh=${PRELOAD_REFRESH_INTERVAL}s)"
echo "Model library:     ${HAILO_OLLAMA_LIBRARY_HOST:-dev-public.hailo.ai:443}"
echo "Service port:      8000 (hailo-ollama port)"
echo "=========================================="

echo ""
echo "=== Start device status ==="
echo "Date: $(date)"
echo "Devices:"
DEV_LISTED=0
for dev in /dev/h1x-* /dev/hailo*; do
  if [ -e "$dev" ]; then
    ls -l "$dev" 2>/dev/null || true
    DEV_LISTED=1
  fi
done
[ "$DEV_LISTED" -eq 1 ] || echo "  No /dev/hailo* or /dev/h1x* device node visible"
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

# Device availability pre-check.
# HailoRT 5.5.0 (libhailort.so.5.5.0) opens /dev/h1x-0, created by the hailo1x_pci driver; the
# legacy 5.2.x driver exposed /dev/hailo0. Both nodes must be mapped in config.yaml "devices:"
# or the container cannot see the NPU and every request fails with
# "status=36 HAILO_DRIVER_OPERATION_FAILED ... Failed to create VDevice".
DEVICE_FOUND=""
for dev in /dev/h1x-* /dev/hailo*; do
  if [ -e "$dev" ]; then
    DEVICE_FOUND="$DEVICE_FOUND $dev"
  fi
done
if [ -n "$DEVICE_FOUND" ]; then
    echo "✓ Detected Hailo device node(s):$DEVICE_FOUND"
else
    echo "ERROR: no Hailo device node visible in this container (looked for /dev/h1x-* and /dev/hailo*)."
    echo "       HailoRT 5.5.0 requires /dev/h1x-0 (legacy 5.2.x used /dev/hailo0)."
    echo "       Check that the hailo1x_pci driver is loaded on the host and that config.yaml"
    echo "       'devices:' maps /dev/h1x-0 (and /dev/hailo0), then restart the add-on."
    echo "       Without the device node hailo-ollama would start but return HTTP 500"
    echo "       'Failed to create VDevice' (status=36) for every model request."
    exit 1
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

PRELOAD_PID=""
STOPPING=0
stop_children() {
    [ "$STOPPING" -eq 1 ] && return 0
    STOPPING=1
    trap - EXIT INT TERM
    echo "Stopping hailo-ollama (pid $HAILO_PID)"
    if [ -n "${PRELOAD_PID:-}" ]; then
        kill "$PRELOAD_PID" 2>/dev/null || true
    fi
    kill "$HAILO_PID" 2>/dev/null || true
    wait "$HAILO_PID" 2>/dev/null || true
}
trap 'stop_children' EXIT INT TERM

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

# ----------------------------------------------------------------------------
# Model preload / keep-alive agent
# ----------------------------------------------------------------------------
# Loads the configured model once with keep_alive (default -1 = never unload) and refreshes it
# periodically, so the HEF stays in NPU memory instead of being reloaded after the 5 minute
# default idle timeout. Settings: preload_model / preload_keep_alive / preload_refresh_interval.
PRELOAD_SCRIPT="${PRELOAD_SCRIPT:-/preload.sh}"
if [ -f "$PRELOAD_SCRIPT" ]; then
    env PRELOAD_MODEL="$PRELOAD_MODEL" \
        PRELOAD_KEEP_ALIVE="$PRELOAD_KEEP_ALIVE" \
        PRELOAD_REFRESH_INTERVAL="$PRELOAD_REFRESH_INTERVAL" \
        AUTO_DOWNLOAD_MODEL="$AUTO_DOWNLOAD" \
        HAILO_OLLAMA_API="http://127.0.0.1:8000" \
        bash "$PRELOAD_SCRIPT" &
    PRELOAD_PID=$!
    echo "Model preload agent started (pid $PRELOAD_PID): model='$PRELOAD_MODEL' keep_alive=$PRELOAD_KEEP_ALIVE refresh=${PRELOAD_REFRESH_INTERVAL}s"
else
    echo "WARNING: $PRELOAD_SCRIPT not found, model preload/keep-alive is disabled."
fi

wait $HAILO_PID
