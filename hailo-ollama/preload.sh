#!/bin/bash
# preload.sh - keep one hailo-ollama model resident on the Hailo-10H NPU.
#
# Sends an Ollama-style load request (POST /api/generate with only "model" and "keep_alive")
# once the API is up, so the HEF is loaded once and stays in NPU memory, then re-sends it
# periodically to refresh the residency timer.
#
# Why the periodic refresh is needed: hailo-ollama 5.5.0 stores the keep_alive of *every*
# request on the loaded model (GenerationContext::load_model). A client that does not send
# "keep_alive" resets it to the 5 minute default, so a model preloaded with keep_alive=-1
# would still be unloaded 5 minutes after such a request. The refresh ping re-applies
# keep_alive=-1 well before that default expires.
#
# Settings come from the environment (run.sh exports them from /data/options.json):
#   PRELOAD_MODEL             "auto" = first downloaded model in /api/tags,
#                             ""/"off"/"none"/"false" = disabled,
#                             or an explicit model name such as "qwen3:1.7b"
#   PRELOAD_KEEP_ALIVE        integer seconds: -1 = never unload (default), 0 = unload only
#   PRELOAD_REFRESH_INTERVAL  seconds between refresh pings, 0 = no refresh (default 240)
#   AUTO_DOWNLOAD_MODEL       true = pull PRELOAD_MODEL when its HEF is not downloaded yet
#   HAILO_OLLAMA_API          API base URL (default http://127.0.0.1:8000)
set -u

API_BASE="${HAILO_OLLAMA_API:-http://127.0.0.1:8000}"
MODEL="${PRELOAD_MODEL:-auto}"
KEEP_ALIVE="${PRELOAD_KEEP_ALIVE:--1}"
REFRESH_INTERVAL="${PRELOAD_REFRESH_INTERVAL:-240}"
AUTO_DOWNLOAD="${AUTO_DOWNLOAD_MODEL:-false}"
RETRY_INTERVAL=60

log() { echo "[preload $(date '+%Y-%m-%d %H:%M:%S')] $*"; }

case "$MODEL" in
  ""|off|OFF|none|NONE|disabled|DISABLED|false|FALSE|no|NO)
    log "disabled (preload_model='$MODEL')."
    exit 0
    ;;
esac

if ! [[ "$KEEP_ALIVE" =~ ^-?[0-9]+$ ]]; then
  log "ERROR: invalid preload_keep_alive='$KEEP_ALIVE' (expected an integer number of seconds, -1 = never unload)."
  exit 1
fi
if ! [[ "$REFRESH_INTERVAL" =~ ^[0-9]+$ ]]; then
  log "WARN: invalid preload_refresh_interval='$REFRESH_INTERVAL', falling back to 240s."
  REFRESH_INTERVAL=240
fi

is_true() {
  case "$(printf '%s' "$1" | tr 'A-Z' 'a-z')" in
    true|1|yes|on) return 0 ;;
    *) return 1 ;;
  esac
}

api_get() { curl -sS --max-time 15 "$API_BASE$1" 2>/dev/null; }
tags_models() { api_get /api/tags | jq -r '.models[]?.name // empty' 2>/dev/null; }
ps_models() { api_get /api/ps | jq -r '.models[]?.name // empty' 2>/dev/null; }

# Sleep that can be interrupted by TERM/INT immediately (see trap below).
nap() {
  sleep "$1" &
  wait $! 2>/dev/null || true
}

STOPPING=0
on_stop() {
  if [ "$STOPPING" -eq 1 ]; then
    exit 0
  fi
  STOPPING=1
  log "stopping."
  exit 0
}
trap on_stop TERM INT

# --- wait until the API answers (run.sh starts this script right after the readiness probe) ---
READY=0
for _ in $(seq 1 30); do
  if curl -sf --max-time 5 "$API_BASE/api/version" >/dev/null 2>&1; then
    READY=1
    break
  fi
  nap 1
done
if [ "$READY" -ne 1 ]; then
  log "ERROR: hailo-ollama API at $API_BASE did not answer; preload abandoned."
  exit 1
fi

# --- load (or unload) with the configured keep_alive ---
send_keep_alive() {
  local payload out code body
  payload="$(jq -cn --arg m "$MODEL" --argjson k "$KEEP_ALIVE" '{model: $m, keep_alive: $k}')"
  out="$(curl -sS --max-time 300 -w '\n%{http_code}' -X POST "$API_BASE/api/generate" \
    -H 'Content-Type: application/json' -d "$payload" 2>&1)" || {
    log "ERROR: request to $API_BASE/api/generate failed: $(printf '%s' "$out" | tr '\n' ' ' | cut -c1-300)"
    return 1
  }
  code="${out##*$'\n'}"
  body="${out%$'\n'*}"
  if [ "$code" != "200" ]; then
    log "ERROR: /api/generate returned HTTP $code: $(printf '%s' "$body" | tr '\n' ' ' | cut -c1-400)"
    return 1
  fi
  log "keep_alive=$KEEP_ALIVE applied to '$MODEL' (done_reason=$(printf '%s' "$body" | jq -r '.done_reason // "?"' 2>/dev/null))."
  return 0
}

# --- keep_alive=0: just make sure the model is unloaded at startup, then stop ---
if [ "$KEEP_ALIVE" -eq 0 ]; then
  if tags_models | grep -qxF "$MODEL"; then
    log "unloading '$MODEL' (preload_keep_alive=0) ..."
    send_keep_alive || exit 1
  else
    log "model '$MODEL' is not downloaded; nothing to unload."
  fi
  exit 0
fi

# --- wait for the model to be available, then load it once ---
LOADED=0
PULL_ATTEMPTED=0
while [ "$LOADED" -ne 1 ]; do
  if [ "$MODEL" = "auto" ] || [ "$MODEL" = "AUTO" ]; then
    CANDIDATE="$(tags_models | head -n 1)"
    if [ -z "$CANDIDATE" ]; then
      log "no downloaded model in /api/tags yet; checking again in ${RETRY_INTERVAL}s (pull one, or set preload_model + auto_download_model: true)."
      nap "$RETRY_INTERVAL"
      continue
    fi
    MODEL="$CANDIDATE"
    log "auto-selected downloaded model '$MODEL' (set preload_model to pin a specific one)."
  fi

  if ! tags_models | grep -qxF "$MODEL"; then
    if is_true "$AUTO_DOWNLOAD" && [ "$PULL_ATTEMPTED" -eq 0 ]; then
      PULL_ATTEMPTED=1
      log "model '$MODEL' is not downloaded yet, pulling it (auto_download_model=true) ..."
      pull_payload="$(jq -cn --arg m "$MODEL" '{model: $m, stream: false}')"
      pull_out="$(curl -sS --max-time 3600 -w '\n%{http_code}' -X POST "$API_BASE/api/pull" \
        -H 'Content-Type: application/json' -d "$pull_payload" 2>&1)" || {
        log "ERROR: pull request failed: $(printf '%s' "$pull_out" | tr '\n' ' ' | cut -c1-300)"
        nap "$RETRY_INTERVAL"
        continue
      }
      if tags_models | grep -qxF "$MODEL"; then
        log "pulled '$MODEL'."
      else
        log "ERROR: pulling '$MODEL' failed: $(printf '%s' "$pull_out" | tr '\n' ' ' | cut -c1-300)"
        nap "$RETRY_INTERVAL"
        continue
      fi
    else
      log "model '$MODEL' is not downloaded locally (not in /api/tags: $(tags_models | tr '\n' ' ')); checking again in ${RETRY_INTERVAL}s."
      nap "$RETRY_INTERVAL"
      continue
    fi
  fi

  log "loading '$MODEL' with keep_alive=$KEEP_ALIVE ..."
  if send_keep_alive; then
    LOADED=1
  else
    log "load failed - hints:"
    log "  Failed to create VDevice  -> NPU busy (hailo-whisper?) or device node missing; retrying in ${RETRY_INTERVAL}s"
    log "  Failed to create LLM      -> HEF incomplete or model too large for this Hailo-10H (4GB vs 8GB)"
    log "  model '...' not found     -> model name typo, compare with /hailo/v1/list"
    nap "$RETRY_INTERVAL"
  fi
done

if [ "$REFRESH_INTERVAL" -eq 0 ]; then
  log "periodic refresh disabled (preload_refresh_interval=0); keep_alive=$KEEP_ALIVE stays until a client request overrides it."
  exit 0
fi
if [ "$REFRESH_INTERVAL" -gt 240 ]; then
  log "WARN: preload_refresh_interval=${REFRESH_INTERVAL}s exceeds the 5 minute default keep_alive window; a client request without keep_alive may let the model unload between refreshes (240 or lower is recommended)."
fi

# --- refresh the residency timer while the model is loaded ---
log "refreshing keep_alive every ${REFRESH_INTERVAL}s (set preload_refresh_interval: 0 to disable)."
ABSENT_LOGGED=0
while true; do
  nap "$REFRESH_INTERVAL"
  if ps_models | grep -qxF "$MODEL"; then
    ABSENT_LOGGED=0
    send_keep_alive || log "WARN: refresh failed, retrying in ${REFRESH_INTERVAL}s."
  else
    # Someone unloaded the model (keep_alive=0) or another model replaced it. Respect that:
    # only refresh while the model is loaded, never reload behind the user's back.
    if [ "$ABSENT_LOGGED" -eq 0 ]; then
      log "'$MODEL' is not loaded right now (unloaded on request or replaced by another model); will refresh again once it is loaded."
      ABSENT_LOGGED=1
    fi
  fi
done
