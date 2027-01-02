ARG BUILD_FROM=ghcr.io/home-assistant/aarch64-base-debian:bookworm
FROM ${BUILD_FROM}

ENV DEBIAN_FRONTEND=noninteractive

# Runtime dependencies for HailoRT / hailo-ollama 5.5.0:
#  - libusb-1.0-0: new dependency of libhailort.so.5.5.0 (5.2.0 did not need it)
#  - libssl3: OpenSSL client used by hailo-ollama to download HEFs from the model library
#  - jq: reads the Home Assistant options file in run.sh
RUN apt-get update && apt-get install -y --no-install-recommends \
        ca-certificates \
        curl \
        jq \
        libssl3 \
        libusb-1.0-0 \
    && rm -rf /var/lib/apt/lists/*

COPY packages/ /tmp/packages/

# Install HailoRT 5.5.0 + Hailo Model Zoo GenAI (hailo-ollama) 5.5.0, then verify the installed
# versions, the 5.5.0 manifest format and that every shared library of hailo-ollama resolves.
RUN set -eux; \
    dpkg -i /tmp/packages/hailort_5.5.0_arm64.deb || true; \
    dpkg -i /tmp/packages/hailo_gen_ai_model_zoo_5.5.0_arm64.deb || true; \
    apt-get update; \
    apt-get install -f -y --no-install-recommends; \
    ldconfig; \
    test "$(dpkg-query -W -f='${Version}' hailort)" = "5.5.0"; \
    test "$(dpkg-query -W -f='${Version}' hailo-gen-ai-model-zoo)" = "5.5.0"; \
    test -x /usr/bin/hailo-ollama; \
    test -f /usr/lib/libhailort.so.5.5.0; \
    grep -q '"hef_filename"' /usr/share/hailo-ollama/models/manifests/qwen2/1.5b/manifest.json; \
    ldd /usr/bin/hailo-ollama > /tmp/hailo-ollama.ldd; \
    ! grep -q 'not found' /tmp/hailo-ollama.ldd; \
    rm -f /tmp/hailo-ollama.ldd /tmp/packages/*.deb; \
    rm -rf /tmp/packages /var/lib/apt/lists/*

EXPOSE 8000

COPY run.sh /run.sh
COPY preload.sh /preload.sh
RUN chmod +x /run.sh /preload.sh

ENTRYPOINT ["/init"]
CMD ["/run.sh"]
