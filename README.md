# Litmus NVR — Docker

Run [Litmus NVR](https://litmusnvr.com) as a Docker container: AI search and alerts for the IP cameras you already have.

## Quick start

```bash
git clone https://github.com/grablo/litmus-docker.git
cd litmus-docker
docker compose up -d
```

Open `http://<this-host>:8128/` for the local screen. The setup code is printed in `docker logs litmus`, or run `docker exec litmus cat /etc/litmus/local/setup_code.txt`. You can also add the device at [app.litmusnvr.com](https://app.litmusnvr.com) to use it from anywhere.

On Docker Desktop (macOS, Windows), see [Docker Desktop](#docker-desktop) first.

Pin a version:

```bash
cp .env.example .env      # set LITMUS_VERSION
docker compose up -d
```

Update by pulling a newer image (the container does not update itself):

```bash
docker compose pull && docker compose up -d
```

On Home Assistant OS or Supervised, use the [add-on](https://github.com/grablo/litmus-hass-addons) instead.

## Docker Desktop

Docker Desktop runs containers in a VM. With `network_mode: host`, port 8128 is not reachable from your Mac or PC until host networking is turned on. Use one of these:

- **Host networking**: Docker Desktop 4.34 or later. Sign in, turn on Settings › Resources › Network › Enable host networking, then apply and restart. The compose file works as is.
- **Published port**: create `docker-compose.override.yml` next to `docker-compose.yml`, run `docker compose up -d`, and open `http://localhost:8128/`.

  ```yaml
  services:
    litmus:
      network_mode: bridge
      hostname: litmus
      ports:
        - "8128:8128"
  ```

  With a published port, Litmus cannot search the network for cameras (add them by address) and Home Assistant cannot find Litmus by itself (add it by address).

## Persistent data

| Volume | Path | Purpose |
|---|---|---|
| `litmus-id` | `/data` | Device identity. Keep it so this stays the same device |
| `litmus-config` | `/etc/litmus` | Settings, including encrypted values |
| `litmus-data` | `/var/litmus` | Recordings, history, AI models, registered faces and plates |
| `litmus-log` | `/var/log/litmus` | Logs |
| `litmus-secure` | `/var/lib/.syscache-litmus` | Keys for the encrypted settings |
| `litmus-zigbee` | `/usr/lib/litmus/zigbee` | Zigbee runtime and paired devices |
| `litmus-models` | `/var/lib/litmus-legacy-share` | Empty on a new install. See below |

Keep every volume when you update. Do not mount anything on `/usr/share/litmus`: it holds the program.

**Updating from Litmus 2.11 or earlier.** Earlier versions kept AI models and registered faces in `litmus-models` on `/usr/share/litmus`. On the first start of a newer image they are moved into `litmus-data`, whether you keep your old `docker-compose.yml` or take the new one. The move copies about 1.5 GB, so that start takes longer. Leave enough free space for the copy; without it the data stays where it is and Litmus keeps using it. After that start, `litmus-models` holds only program files and can be removed from the compose file, unless `docker logs litmus` shows `left in place`.

## Hardware

The container uses `network_mode: host` and needs outbound internet for remote access. Network cameras need no extra setup. For physical devices, uncomment the lines in `docker-compose.yml`; none of them needs `privileged`.

| Feature | Add to `docker-compose.yml` |
|---|---|
| Audio | `devices: /dev/snd` and `LITMUS_START_PULSE=1`, or mount the host PulseAudio socket |
| USB camera | `devices: /dev/video0`, `/dev/media0` and `volumes: /run/udev:/run/udev:ro` |
| USB serial | `devices: /dev/ttyUSB0` |
| Zigbee dongle | `devices: /dev/ttyACM0` |
| GPU for AI (Intel integrated GPU, AMD) | `devices: /dev/dri` (Litmus 2.9.3 and later). The drivers are in the image. |

**GPU for AI.** Run `ls /dev/dri` on the host. If it lists `renderD128`, uncomment the `/dev/dri` line in `docker-compose.yml` and run `docker compose up -d`. Then open Settings › Performance › AI processor in Litmus and choose **Auto-select**. If the host has no `/dev/dri`, leave the line commented out: Docker does not start the container when a listed device is missing. Litmus uses the CPU without it.

Device passthrough needs a real Linux host. Docker Desktop on Windows and macOS runs in a VM and cannot pass USB devices through.

## Image

Images are published to `ghcr.io/grablo/litmus-nvr` for `linux/amd64` and `linux/arm64`. The same images are on Docker Hub as `litmusnvr/litmus-nvr`. Each image is built from the official release `.deb`. To build it yourself:

```bash
docker build --build-arg LITMUS_VERSION=2.4.0 -t ghcr.io/grablo/litmus-nvr:2.4.0 .
```

## Home Assistant discovery

Home Assistant finds Litmus by itself (Settings › Devices & services › Discovered) once Home Assistant is turned on in Litmus
(Settings › Integrations). The container runs its own avahi-daemon for this — host networking is required (the default in
`docker-compose.yml`).

- If the host already runs avahi-daemon, mount its socket instead (the two commented volume lines in `docker-compose.yml`).
  Two mDNS responders on one host make discovery unreliable.
- `LITMUS_AVAHI=0` turns advertising off; add Litmus in Home Assistant by its address (shown in Litmus › Settings › Integrations).

## Logs

```bash
docker logs -f litmus
```

Set `LITMUS_LOG_STDOUT=0` to stop mirroring the log file to the container output.

## Health check

The image's health check calls the local server at `http://127.0.0.1:8128/api/v1/health`. It shows whether Litmus NVR is responding, not whether the host has internet access. If you turn off the local server or change its port in `local_server.json`, set `healthcheck: disable: true` in `docker-compose.yml`.

## License

This repository contains only packaging. Litmus NVR itself is proprietary software of Grablo Inc. By using it you agree to the [Terms of Service](https://litmusnvr.com/terms). It is free for your own home or business; installers and security companies serving customers need a partner agreement.
