# Hailo Local LLM Add-on (HailoRT / hailo-ollama 5.5.0)

## Prerequisites
1. Hardware: Raspberry Pi 5 development board + AI HAT+ 2 (with Hailo-10H AI accelerator chip)
2. System environment: Home Assistant OS is running, and the Hailo driver has been deployed
3. Driver verification: The device node exists in the system, indicating that the driver is loaded correctly — `/dev/h1x-0` for the 5.5.0 driver (`hailo1x_pci`, required by HailoRT 5.5.0), `/dev/hailo0` for the legacy 5.2.x driver. The add-on maps both nodes (`devices:` in `config.yaml`); if neither is visible inside the container the add-on stops with an explicit error, because every model request would otherwise fail with `500 Failed to create VDevice` (`status=36`).

## Runtime versions
- HailoRT: **5.5.0** (`hailort_5.5.0_arm64.deb`)
- Hailo Model Zoo GenAI / hailo-ollama: **5.5.0** (`hailo_gen_ai_model_zoo_5.5.0_arm64.deb`)
- `libhailort.so.5.5.0` additionally depends on `libusb-1.0-0`; OpenSSL (`libssl3`) is used to download models from the Hailo model library.

## Usage
1. Install this Add‑on in Home Assistant and start the service.
2. Go to the Add‑on’s Logs page and confirm that the service started successfully and is running without errors. The log prints the installed HailoRT / hailo-ollama versions, the synced model manifests and the VDevice group id.
3. Models available with 5.5.0: `qwen2:1.5b`, `qwen2.5:1.5b`, `qwen2.5-coder:1.5b`, `llama3.2:1b`, `deepseek-r1:1.5b`, `gemma4:e2b`, `qwen3:1.7b`, `qwen3:4b`.
   List them with `curl http://<HA-IP>:8000/hailo/v1/list` and pull one with
   `curl http://<HA-IP>:8000/api/pull -H 'Content-Type: application/json' -d '{"model":"qwen2:1.5b","stream":true}'`.
4. Install the companion conversation integration via HACS:
- Open the HACS management page, click the three‑dot menu in the upper right corner, and select Custom repositories.
- Enter the repository URL https://github.com/sgeorgakis/hailo-ollama-hass and select Integration as the category, then confirm to add.
- Find Hailo Ollama in the HACS integration list and click to download and install it.
- After installation, restart Home Assistant to apply the integration.
- Go to Settings → Devices & Services, click Add Integration, search for and select Hailo Ollama, then follow the on‑screen guide to complete the configuration parameters such as service connection and model selection.

## Upgrading from 5.2.0 (add-on 1.0.3 and earlier)
- hailo-ollama 5.5.0 uses a new manifest format (`hef_filename`) and a new HEF blob layout (`blob/<hef_filename>` + `<hef_filename>.version`). The add-on rebuilds the manifest directory from the installed 5.5.0 package on every start and removes the legacy 5.2.x `blob/sha256_*` files automatically.
- Models cached by 5.2.0 are not reusable by 5.5.0 and must be pulled again (they are downloaded on demand).
- The model `deepseek_r1:1.5b` was renamed to `deepseek-r1:1.5b` upstream.

## Options / environment
- `preload_model` (default `auto`): model loaded automatically once the service is up. `auto` picks the first downloaded model listed in `/api/tags`; `off` (or empty) disables preloading; or set an explicit model name, e.g. `qwen3:1.7b`.
- `preload_keep_alive` (default `-1`): `keep_alive` sent with the preload request, in seconds. `-1` = never unload (model stays in NPU memory), `0` = unload the model at startup, `> 0` = idle timeout in seconds.
- `preload_refresh_interval` (default `240`): seconds between refresh pings of the preload agent, `0` = load only once at startup. Needed because hailo-ollama 5.5.0 stores the `keep_alive` of *every* request on the loaded model: a client that does not send `keep_alive` resets it to the 5 minute default, so without a refresh ping the model would still be unloaded 5 minutes after such a request. Keep this value below 240.
- `auto_download_model` (default `false`): when `true`, the preload agent pulls `preload_model` via `/api/pull` if its HEF is not downloaded yet.
- `vdevice_group_id` (default `HAILO_SHARED`): passed to 5.5.0 as `HAILO_OLLAMA_VDEVICE_GROUP_ID` for sharing the device with other HailoRT applications (for example the Hailo Whisper add-on).
- `OLLAMA_HOST` (fixed `0.0.0.0:8000`): 5.5.0 reads the listen address from this variable; the old `/etc/xdg/hailo-ollama/hailo-ollama.json` file was removed upstream in 5.3.0.
- `HAILO_OLLAMA_LIBRARY_HOST` (optional, default `dev-public.hailo.ai:443`): override the model library host if needed.
- Persistent data is stored under `/media/hailo/hailo-ollama/models` (`blob/` for HEF models, `manifests/` synced from the package).
- The legacy `keep_alive` option (`"300m"`) is **not** read by hailo-ollama 5.5.0 (nothing in 5.5.0 interprets `OLLAMA_KEEP_ALIVE`); it is kept only for configuration compatibility. Use `preload_keep_alive` / per-request `"keep_alive"` instead.

## Keeping a model loaded
`preload.sh` (started by `run.sh` right after the service becomes ready) sends `POST /api/generate` with only `{"model": "<preload_model>", "keep_alive": <preload_keep_alive>}`:

1. at startup it loads the model once (`keep_alive: -1` by default, so the HEF stays in NPU memory). If the model is not downloaded yet (`preload_model: auto` with an empty `/api/tags`, or an explicit name whose HEF is missing) or loading fails (e.g. `VDevice` busy because Hailo Whisper is running), the agent retries every 60 seconds until it succeeds — no add-on restart needed after pulling a model or freeing the NPU. With `auto_download_model: true` a missing explicit model is pulled via `/api/pull` first.
2. every `preload_refresh_interval` seconds it re-sends the same request, but **only if the model is still loaded** (`/api/ps`). If you unload it with `keep_alive: 0` or switch to another model, the agent logs it and waits instead of reloading behind your back; it resumes refreshing as soon as the model is loaded again.
3. `preload_keep_alive: 0` does not load anything: the agent only sends an unload request at startup (and exits), e.g. to make sure the NPU is free for other add-ons.

Log lines are prefixed with `[preload HH:MM:SS]` (the add-on log shows how the selection went: `auto-selected downloaded model ...`, `keep_alive=-1 applied ...`, `refreshing keep_alive every 240s`). To disable the feature set `preload_model: "off"` (or `preload_refresh_interval: 0` to load only once at startup).

## Troubleshooting
- `HTTP 500 ... Failed to create VDevice` / `Expected::expect() failed with status=36` (`HAILO_DRIVER_OPERATION_FAILED`): the container cannot open the NPU. Check that the add-on log shows `✓ Detected Hailo device node(s)` (it should list `/dev/h1x-0`), that the host has the `hailo1x_pci` driver loaded (`lsmod | grep hailo`), and that no other add-on (e.g. Hailo Whisper) is holding the device.
- `HTTP 500 ... LLM not loaded`: a previous load of the same model failed and 5.5.0 kept the failed path cached. Unload with `curl ... -d '{"model":"<name>","keep_alive":0}'` (or restart the add-on) and look for the first real error (`Failed to create VDevice` / `Failed to create LLM`) in the log.
- `qwen3:4b` is the largest 5.5.0 model and only fits the 8 GB variant of the Hailo-10H; on 4 GB boards use `qwen3:1.7b`, `qwen2.5:1.5b` or `llama3.2:1b`.
