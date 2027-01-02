## 1.0.6
- Keep the model resident on the NPU: new `preload.sh` agent loads a model at startup with `keep_alive: -1` (never unload) and refreshes it periodically, because hailo-ollama 5.5.0 replaces the loaded model's `keep_alive` with the value of every request (a client that omits `keep_alive` resets it to the 5 minute default and the model is unloaded after 5 idle minutes).
- New Home Assistant options: `preload_model` (`auto` = first downloaded model in `/api/tags`, `off` to disable, or an explicit name such as `qwen3:1.7b`), `preload_keep_alive` (integer seconds, default `-1`; `0` = unload only), `preload_refresh_interval` (seconds between refresh pings, default `240`, `0` = load once only).
- `auto_download_model` now actually works for the preload model: if the selected model is not downloaded yet it is pulled via `/api/pull` before loading.
- The preload agent never reloads a model that was unloaded on purpose (`keep_alive: 0`) or replaced by another model; it only refreshes it while it is loaded. If the model is not downloaded yet or loading fails (`VDevice` busy, HEF missing) it retries every 60 s instead of giving up, so pulling a model or stopping another NPU user needs no restart.
## 1.0.5
- Fix `Failed to create VDevice` (`status=36 HAILO_DRIVER_OPERATION_FAILED`, surfaced to API clients as `500 LLM not loaded`): HailoRT / driver 5.5.0 creates the Hailo-10H device node `/dev/h1x-0` (`hailo1x_pci`), while `config.yaml` only mapped the legacy `/dev/hailo0`, so `libhailort.so.5.5.0` could not open the NPU inside the container. `devices:` now maps both `/dev/h1x-0` and `/dev/hailo0`.
- Startup log lists every visible `/dev/h1x-*` / `/dev/hailo*` node, and the add-on now fails fast with an explicit error if no Hailo device node is mapped into the container (instead of starting and returning HTTP 500 on every model request).
## 1.0.4
- Complete HailoRT / hailo-ollama 5.5.0 support:
  - Build verifies the installed `hailort` and `hailo-gen-ai-model-zoo` packages are 5.5.0, that the 5.5.0 manifest format (`hef_filename`) is present, and that all shared-library dependencies of `hailo-ollama` resolve (including `libusb-1.0-0` newly required by `libhailort.so.5.5.0`, and `libssl3`/`jq`).
  - Fix Home Assistant options never being read (`CONFIG_PATH` typo) so `vdevice_group_id` is passed to 5.5.0 via `HAILO_OLLAMA_VDEVICE_GROUP_ID`.
  - Rebuild the persistent manifest directory from the installed 5.5.0 package on every start and validate the 5.5.0 manifest format. Renamed/new models (`deepseek-r1:1.5b`, `gemma4:e2b`, `qwen3:1.7b`, `qwen3:4b`) are picked up automatically and stale/truncated manifests can no longer abort startup.
  - Migrate the model blob cache: remove legacy 5.2.x `blob/sha256_*` HEFs and interrupted `*.tmp` files (5.5.0 stores `blob/<hef_filename>` + `<hef_filename>.version` and re-downloads on demand).
  - Startup now stops immediately with a clear error if `hailo-ollama` exits during initialization or has unresolved shared libraries, and logs the installed HailoRT / hailo-ollama versions.
  - `config.yaml`: `OLLAMA_HOST` now uses the 5.5.0 `host:port` form (`0.0.0.0:8000`), removed the unused `OLLAMA_PORT`.
## 1.0.3
update hailort_5.5.0
## 1.0.2
Update "VDEVICE_GROUP_ID" to be configurable.
## 1.0.1
- Fix bugs
## 1.0.0
- Add Hailo-10H device suport.
