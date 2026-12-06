# ============================================================================
# Litmus NVR — runtime container image
# ----------------------------------------------------------------------------
# The Litmus binary is NOT committed to this repo. The image is built by
# downloading the official release .deb from the public CDN (downloads.litmusnvr.com)
# and extracting its files (the package install scripts are not run).
#
# Build:
#   docker build --build-arg LITMUS_VERSION=2.4.0 -t ghcr.io/grablo/litmus-nvr:2.4.0 .
#   (multi-arch builds are handled by .github/workflows/build-image.yml)
#
# Base image: debian:13-slim (trixie).
#
# Was debian:11-slim (bullseye) on the theory that it had to match the
# controller's build ABI. Measured 2026-09-22 — it does not:
#
#   · the binary needs at most GLIBC_2.30 (bullseye itself ships 2.31), so any
#     newer base satisfies it — glibc is backward compatible in this direction
#   · of the 78 SONAMEs it needs, 64 are bundled in /usr/lib/litmus (141 files);
#     only 14 come from this image, and all 14 resolve on trixie
#     (the one that could have moved is libvlc.so.5 — trixie is still VLC 3.x)
#   · the 27 runtime packages below all resolve on bookworm and trixie
#
# The move was forced: Debian 11 is now oldoldstable and its security suite is
# mid-migration to the archive — the bullseye-security *index* is still served
# while its *pool* is empty, so `apt-get install` fetches a 404 and the build
# dies. Nothing we could pin around (checked deb.debian.org, security.debian.org,
# archive.debian.org and two mirrors; snapshot.debian.org works but freezes us
# in the past). trixie is current stable and matches the Raspberry Pi images we
# already ship (rpios_trixie).
#
# The controller's own builder (docker/builder in litmus-controller) stays on
# bullseye — 141 bundled libraries are matched to it there, and its output runs
# on later releases anyway. That is a different decision from this one.
# ============================================================================
FROM debian:13-slim

# Litmus version to fetch. The .deb architecture (amd64|arm64) is derived at build
# time from the image itself via `dpkg --print-architecture` — robust under buildx
# emulation and any builder that doesn't pass TARGETARCH.
ARG LITMUS_VERSION=2.4.0

# The deb adds /usr/share/litmus/product.json (edition marker read by the controller).

ENV DEBIAN_FRONTEND=noninteractive \
    LD_LIBRARY_PATH=/usr/lib/litmus

# Marker the controller reads (IsRunningInContainer) to detect a containerized
# deployment → disables in-app OTA and reports `containerized` to the web app.
ENV GRABLO_CONTAINER=1

# OCI image metadata
LABEL org.opencontainers.image.title="Litmus NVR" \
      org.opencontainers.image.description="Litmus NVR controller as a Docker container — network/IoT/AI/remote-control alongside Home Assistant." \
      org.opencontainers.image.source="https://github.com/grablo/litmus-docker" \
      org.opencontainers.image.url="https://litmusnvr.com" \
      org.opencontainers.image.vendor="Grablo Inc." \
      org.opencontainers.image.version="${LITMUS_VERSION}" \
      org.opencontainers.image.licenses="LicenseRef-Proprietary"

# Runtime dependencies
RUN apt-get update && apt-get install -y --no-install-recommends \
      vlc libvlc5 libxss1 libltdl7 libssh2-1 libcurl4 libatomic1 \
      libusb-1.0-0 libpq5 unixodbc libpulse0 libvulkan1 \
      pulseaudio pulseaudio-utils alsa-utils libharfbuzz0b libxml2 \
      libfreetype6 mosquitto ca-certificates curl \
      avahi-daemon avahi-utils dbus \
      libxcursor1 libxinerama1 libxrandr2 libxi6 libwayland-cursor0 \
      libgstreamer1.0-0 libgstreamer-plugins-base1.0-0 \
      tzdata \
 && rm -rf /var/lib/apt/lists/*
# ★ tzdata(2.5.0 장치 시간대) — 없으면 `TZ=Asia/Seoul` 도, 화면이 정해 주는 시간대(SET_TIMEZONE)도 읽을 zoneinfo 파일이 없어
#   UTC 로 돈다. 그러면 녹화 파일 이름·알림 시간대(「밤에만」)·스케줄이 사용자 시간대와 어긋난다(2026-11-16 시놀로지 신고).
# ★ libxi6 는 2026-09-22 trixie 전환에서 **명시로 옮긴 것**이다. bullseye 에서는
#   다른 패키지의 전이 의존으로 딸려와 목록에 없어도 됐는데, trixie 에서 그 체인이
#   끊겨 `libXi.so.6 => not found` 가 났다(본체와 미디어 라이브러리 둘 다).
#   배포 중인 1.29.1(bullseye) 이미지는 미해결 0 건이라 이것은 전환이 만든 회귀다.
#   전이 의존에 기대면 베이스가 바뀔 때마다 같은 일이 난다 — 필요한 것은 적어 둔다.

# GPU user-space drivers (Litmus 2.9.3+, litmus-controller docs/ai_engine_selection_plan.md §7.2A) — the user passes only /dev/dri.
#   · Vulkan (all arches): libvulkan1 + mesa-vulkan-drivers — AMD / Intel GPUs show up for person · vehicle detection (ncnn Vulkan).
#   · Intel GPU compute for OpenVINO GPU (amd64 only): OpenCL ICD loader + Intel compute-runtime — "standard" for Gen12+ (Tiger Lake,
#     Alder Lake-N / N100, Arc …) and "legacy1" for Gen8–11 (e.g. UHD 620), see intel/compute-runtime LEGACY_PLATFORMS.md.
#   Ported verbatim from Frigate (blakeblackshear/frigate docker/main/install_deps.sh, dev branch, 2026-12-06): same packages, versions and
#   sha256 digests. Left out: NPU packages and the VA-API / QSV media stack (Litmus does not use them for AI). NVIDIA needs the host driver +
#   NVIDIA Container Toolkit — nothing to ship here (same as Frigate).
RUN apt-get update && apt-get install -y --no-install-recommends mesa-vulkan-drivers ocl-icd-libopencl1 wget \
 && rm -rf /var/lib/apt/lists/*
RUN set -eux; \
    if [ "$(dpkg --print-architecture)" = "amd64" ]; then \
      mkdir -p /tmp/intel && cd /tmp/intel; \
      fetch() { wget -q "$1"; echo "$2  $(basename "$1")" | sha256sum -c -; }; \
      fetch https://github.com/intel/compute-runtime/releases/download/26.14.37833.4/libigdgmm12_22.9.0_amd64.deb 9d712f71c18baee076de9961dda71e8089291e1bd0deb5d649ab5ba5de114f97; \
      fetch https://github.com/intel/compute-runtime/releases/download/24.35.30872.36/intel-opencl-icd-legacy1_24.35.30872.36_amd64.deb bbe71e4f414259e06a10cde72c29a2bd78d41b2bb2f6f8463b1806797fe66e85; \
      fetch https://github.com/intel/compute-runtime/releases/download/24.35.30872.36/intel-level-zero-gpu-legacy1_1.5.30872.36_amd64.deb 40dfbd15ab62de036a00824b304a2aa1fa2d81ad60ef83da09cfe3c5a80c429f; \
      fetch https://github.com/intel/intel-graphics-compiler/releases/download/igc-1.0.17537.24/intel-igc-opencl_1.0.17537.24_amd64.deb dd016400f87fa2b6a9fa9fbcca7eb4a2629174a29de679709f9bec5cede88b0e; \
      fetch https://github.com/intel/intel-graphics-compiler/releases/download/igc-1.0.17537.24/intel-igc-core_1.0.17537.24_amd64.deb c1e1ecdfe2064c047c552651cfdcdafc504f2033afafba65654338b880048b67; \
      fetch https://github.com/intel/compute-runtime/releases/download/26.14.37833.4/intel-opencl-icd_26.14.37833.4-0_amd64.deb 2e15eeb4fe9c1bba467a655967373eec6a20dd04cc7159de53c359f17ab53e41; \
      fetch https://github.com/intel/compute-runtime/releases/download/26.14.37833.4/libze-intel-gpu1_26.14.37833.4-0_amd64.deb 34ce5791160d87ce6d54edb558a4030858ee1dad2afb067b9c5c58d4cde774c6; \
      fetch https://github.com/intel/intel-graphics-compiler/releases/download/v2.32.7/intel-igc-opencl-2_2.32.7+21184_amd64.deb 3c9bddbfe558279402bbeaabcf9c63b8de46b956b0ad9625415fd35dda53ad52; \
      fetch https://github.com/intel/intel-graphics-compiler/releases/download/v2.32.7/intel-igc-core-2_2.32.7+21184_amd64.deb 64e5230788e3a31e611e8d815a141b1facb91e5f0ef239233ef3f0614bfe3fd6; \
      fetch https://github.com/oneapi-src/level-zero/releases/download/v1.28.2/level-zero_1.28.2+u22.04_amd64.deb 9015a579abef960166f8e943858d5c81fd4199a960f07260c1da66038257effb; \
      dpkg -i libigdgmm12_22.9.0_amd64.deb; \
      apt-get update; dpkg -i *.deb || apt-get install -f -y --no-install-recommends; \
      cd / && rm -rf /tmp/intel /var/lib/apt/lists/*; \
    fi

# avahi-daemon · avahi-utils · dbus: Home Assistant finds Litmus by itself (zeroconf _litmus-nvr._tcp). The controller publishes with
#   avahi-publish-service when it is there (MdnsAdvertiser.cpp); entrypoint.sh starts dbus + avahi in the container unless the host's
#   avahi socket is mounted or LITMUS_AVAHI=0 — the official Homebridge image does the same (ENABLE_AVAHI). Needs host networking.

# Download the public release .deb and extract its files (install scripts not run)
RUN set -eux; \
    arch="$(dpkg --print-architecture)"; \
    curl -fsSL -o /tmp/litmus.deb "https://downloads.litmusnvr.com/releases/litmus/litmus-nvr_${LITMUS_VERSION}_${arch}.deb"; \
    dpkg-deb -x /tmp/litmus.deb /tmp/litmus-root; \
    cp -a /tmp/litmus-root/usr/bin/litmus /usr/bin/; \
    cp -a /tmp/litmus-root/usr/lib/litmus /usr/lib/; \
    cp -a /tmp/litmus-root/usr/share/litmus /usr/share/; \
    # License and copyright. Outside every volume, so they always follow the image.
    cp -a /tmp/litmus-root/usr/share/doc/litmus /usr/share/doc/ 2>/dev/null || true; \
    # Image-owned copy of what must follow the image, not the volume: compose mounts a volume on /usr/share/litmus
    # (models, face DB), which hides the image's local screen (www/spot), default sounds (sounds), message catalogs
    # (locales/<code>.json) and edition marker (product.json) after the first run. entrypoint.sh copies these back on every start.
    mkdir -p /opt/litmus-image; \
    cp -a /tmp/litmus-root/usr/share/litmus/www /opt/litmus-image/www 2>/dev/null || true; \
    cp -a /tmp/litmus-root/usr/share/litmus/sounds /opt/litmus-image/sounds 2>/dev/null || true; \
    cp -a /tmp/litmus-root/usr/share/litmus/locales /opt/litmus-image/locales 2>/dev/null || true; \
    cp -a /tmp/litmus-root/usr/share/litmus/product.json /opt/litmus-image/product.json 2>/dev/null || true; \
    rm -rf /tmp/litmus.deb /tmp/litmus-root; \
    ldconfig /usr/lib/litmus

COPY entrypoint.sh /entrypoint.sh
COPY healthcheck.sh /usr/local/bin/litmus-healthcheck
RUN sed -i 's/\r$//' /entrypoint.sh /usr/local/bin/litmus-healthcheck \
 && chmod +x /entrypoint.sh /usr/local/bin/litmus-healthcheck /usr/bin/litmus/litmus

WORKDIR /usr/bin/litmus

# Liveness: the local server answers right now. litmus runs as PID 1, so the container
# exits if it dies; this also flags a hung process. It says nothing about the internet:
# the local screen and recording work without it. (The old check searched the log for
# "MQTT connected", and that line stays in the log volume, so it stayed healthy forever.)
# It follows the device's own local_server.json (off on purpose = healthy, a moved port is asked
# on that port) — the old inline check only knew GRABLO_LOCAL_SERVER and always asked 8128 (QA D-135).
HEALTHCHECK --interval=30s --timeout=5s --start-period=60s --retries=3 \
  CMD ["/usr/local/bin/litmus-healthcheck"]

ENTRYPOINT ["/entrypoint.sh"]
