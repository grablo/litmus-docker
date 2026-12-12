#!/bin/bash
# ============================================================================
# Litmus container entrypoint
#   Does only what the container needs at startup, then runs litmus as PID 1.
# ============================================================================
set -e

DATA_DIR="${LITMUS_DATA_DIR:-/data}"

# 1) Device identity persistence
#    Keep the device identity stable across container recreation so it stays the
#    same paired device. Without it, the device must be re-paired.
if [ -s "${DATA_DIR}/machine-id" ]; then
    cp "${DATA_DIR}/machine-id" /etc/machine-id
elif [ ! -s /etc/machine-id ]; then
    cat /proc/sys/kernel/random/uuid | tr -d '-' > /etc/machine-id
    if [ -d "${DATA_DIR}" ] || mkdir -p "${DATA_DIR}" 2>/dev/null; then
        cp /etc/machine-id "${DATA_DIR}/machine-id" 2>/dev/null || true
    fi
fi

# 1b) Host name persistence (QA D-365, 2026-11-26)
#    The controller ties its settings and secrets key to /etc/machine-id + /etc/hostname
#    (litmus-controller src/grablo-common/Util_Crypto.cpp get_system_identifier). On a bridge
#    network Docker gives every new container a random host name, so recreating the container
#    for an image update changed the key, and the controller deleted the settings and secrets it
#    could no longer read. Keep the first host name in the data volume and put it back into
#    /etc/hostname on every start, as with machine-id above. Only the file changes; the kernel
#    host name is left alone. With network_mode: host the saved name is the host's own name.
#    Newer controllers (QA D-365 key file) save the key itself in the litmus-secure volume on its first start and no
#    longer reads the host name after that (Util_Crypto.cpp, kInstallKeyFile). This step is kept
#    so that first start still finds the old key: an install made by an older image may be
#    recreated straight onto the new one, and its key can only be derived from the old name.
if [ -s "${DATA_DIR}/hostname" ]; then
    SAVED_HOSTNAME="$(head -n 1 "${DATA_DIR}/hostname")"
    if [ -n "${SAVED_HOSTNAME}" ] && [ "$(head -n 1 /etc/hostname 2>/dev/null)" != "${SAVED_HOSTNAME}" ]; then
        printf '%s\n' "${SAVED_HOSTNAME}" > /etc/hostname 2>/dev/null \
            || echo "[entrypoint] WARN: could not restore the saved host name — settings may not be readable"
    fi
elif [ -s /etc/hostname ] && { [ -d "${DATA_DIR}" ] || mkdir -p "${DATA_DIR}" 2>/dev/null; }; then
    head -n 1 /etc/hostname > "${DATA_DIR}/hostname" 2>/dev/null || true
fi
echo "[entrypoint] device identity ready"

# 2) Library cache
ldconfig /usr/lib/litmus 2>/dev/null || true

# 2b) Keep what the device writes under /var/litmus, not in the program folder.
#     The controller writes into five folders of /usr/share/litmus: vision (AI models, registered faces and plates, training images,
#     place media), lpr, tts, stt (downloaded models) and media (sound files from a place import). The rest of /usr/share/litmus is
#     the program (local screen, sounds, fonts, catalogs). The paths stay as they are — saved settings hold full paths such as
#     /usr/share/litmus/media/<place>/... (litmus-controller PlaceTransfer.cpp) — so each of the five becomes a link into
#     /var/litmus/share, and the image's program files are used as shipped.
#     Litmus 2.11 and earlier kept the whole of /usr/share/litmus in the litmus-models volume. That data is carried over once:
#       · from the old volume still mounted on /usr/share/litmus (compose file not changed), or
#       · from the old volume mounted on /var/lib/litmus-legacy-share (current docker-compose.yml).
#     A folder is deleted only after every file in it is found in /var/litmus/share. Anything doubtful (no space, a failed copy)
#     leaves the folder where it is and the device keeps using it there.
#     A folder that is itself a mount (one host folder per model folder, as some NAS templates do) is left in place.
SHARE=/usr/share/litmus
IMG=/opt/litmus-image/share
STORE=/var/litmus/share
LEGACY=/var/lib/litmus-legacy-share
MOVABLE="vision lpr tts stt media"

is_mount() { awk -v p="$1" '$5 == p { found = 1 } END { exit !found }' /proc/self/mountinfo; }

# carry_over <old folder> <new folder>: put every file of <old> into <new>, then delete <old>. Non-zero keeps <old>.
carry_over() {
    local old="$1" new="$2" bundled="$IMG/$(basename "$1")" need free f list missing=0 mine=0
    { [ -d "$old" ] && [ ! -L "$old" ]; } || return 0
    list=$(mktemp) || return 1
    if ! ( cd "$old" && find . ! -type d -print0 ) > "$list"; then
        rm -f "$list"
        echo "[entrypoint] WARN: could not list $old — left in place"
        return 1
    fi
    while IFS= read -r -d '' f; do
        if [ ! -e "$new/$f" ] && [ ! -L "$new/$f" ]; then
            missing=$((missing + 1))
            [ -e "$bundled/$f" ] || mine=$((mine + 1))   # program files from the image are not news
        fi
    done < "$list"
    if [ "$missing" -gt 0 ]; then
        need=$(du -sk "$old" 2>/dev/null | cut -f1)
        free=$(df -Pk "$STORE" 2>/dev/null | awk 'NR == 2 { print $4 }')
        if [ -n "$need" ] && [ -n "$free" ] && [ "$need" -gt "$free" ]; then
            rm -f "$list"
            echo "[entrypoint] WARN: not enough free space in $STORE to move $old (${need} KB) — left in place"
            return 1
        fi
        if [ ! -e "$new" ]; then
            rm -rf "$new.partial"
            if ! cp -a "$old" "$new.partial" || ! mv "$new.partial" "$new"; then
                rm -rf "$new.partial" "$list"
                echo "[entrypoint] WARN: could not copy $old to $new — left in place"
                return 1
            fi
        elif ! cp -a --update=none "$old/." "$new/"; then
            rm -f "$list"
            echo "[entrypoint] WARN: could not copy $old into $new — left in place"
            return 1
        fi
    fi
    # Every file of <old> must now be in <new> before <old> goes.
    while IFS= read -r -d '' f; do
        if [ ! -e "$new/$f" ] && [ ! -L "$new/$f" ]; then
            rm -f "$list"
            echo "[entrypoint] WARN: $new/$f is missing after the copy — $old left in place"
            return 1
        fi
    done < "$list"
    rm -f "$list"
    rm -rf "$old" || { echo "[entrypoint] WARN: could not delete $old after moving it"; return 1; }
    [ "$mine" -gt 0 ] && echo "[entrypoint] moved $mine file(s) from $old to $new"
    return 0
}

if ! { is_mount /var/litmus || [ -L /var/litmus ]; }; then
    echo "[entrypoint] WARN: /var/litmus is not a volume — AI models and registrations are lost when the container is recreated"
elif ! mkdir -p "$STORE" 2>/dev/null; then
    echo "[entrypoint] WARN: cannot create $STORE (/var/litmus not writable?) — AI models and registrations stay in $SHARE"
else
    for d in $MOVABLE; do
        carry_over "$LEGACY/$d" "$STORE/$d" || true
        old="$SHARE/$d"
        if [ -L "$old" ]; then
            [ "$(readlink "$old")" = "$STORE/$d" ] && { mkdir -p "$STORE/$d"; continue; }
            rm -f "$old"
        elif is_mount "$old"; then
            echo "[entrypoint] $old is a mounted folder — kept there"
            continue
        elif ! carry_over "$old" "$STORE/$d"; then
            continue
        fi
        mkdir -p "$STORE/$d"
        ln -s "$STORE/$d" "$old" || echo "[entrypoint] WARN: could not link $old to $STORE/$d"
    done
    # Program files that ship inside those folders (vision/mbv2_035_feat.onnx, media/sample.*): from the image, on every start.
    for d in $MOVABLE; do
        if [ -d "$IMG/$d" ] && [ -L "$SHARE/$d" ]; then
            cp -a "$IMG/$d/." "$STORE/$d/" || echo "[entrypoint] WARN: could not copy the bundled files of $d"
        fi
    done
fi

# 2c) /usr/share/litmus mounted as a whole (Litmus 2.11 compose file, or a host folder): it hides the image's program files.
#     Refresh the local screen (www/spot), the default sounds, the message catalogs (locales/<code>.json — read by the controller,
#     src/litmus-common/LocaleCatalog.h) and the edition marker (product.json) on every start so an image update reaches them, and
#     copy in the other program files only where missing (a host folder starts empty). The five folders above are not touched here.
if is_mount "$SHARE" && [ -d "$IMG" ]; then
    rm -rf "$SHARE/www"
    [ -d "$IMG/www" ] && cp -a "$IMG/www" "$SHARE/www"
    rm -rf "$SHARE/sounds"
    [ -d "$IMG/sounds" ] && cp -a "$IMG/sounds" "$SHARE/sounds"
    rm -rf "$SHARE/locales"
    [ -d "$IMG/locales" ] && cp -a "$IMG/locales" "$SHARE/locales"
    if [ -f "$IMG/product.json" ]; then
        cp -f "$IMG/product.json" "$SHARE/product.json"
    else
        rm -f "$SHARE/product.json"
    fi
    for e in "$IMG"/* "$IMG"/.[!.]*; do
        [ -e "$e" ] || continue
        case " $MOVABLE " in *" $(basename "$e") "*) continue ;; esac
        cp -a --update=none "$e" "$SHARE/" || echo "[entrypoint] WARN: could not copy $(basename "$e") into $SHARE"
    done
fi

# 3) Audio
#    By default an external PulseAudio (host socket mount, or HA audio:true) is used.
#    Set LITMUS_START_PULSE=1 (with /dev/snd) to start PulseAudio inside the container.
if [ "${LITMUS_START_PULSE}" = "1" ] && command -v pulseaudio >/dev/null 2>&1; then
    echo "[entrypoint] starting in-container PulseAudio (system mode)..."
    pulseaudio --system --disallow-exit --disallow-module-loading=0 --daemonize=yes --realtime 2>/dev/null || \
        echo "[entrypoint] WARN: failed to start pulseaudio — audio disabled"
fi
[ -n "${PULSE_SERVER}" ] && echo "[entrypoint] PULSE_SERVER=${PULSE_SERVER}"

# 4) Remove stale single-instance lock.
#    litmus records its PID in /run/litmus.pid. In a container it runs as PID 1,
#    and /run persists across restarts, so a leftover lock (PID 1 is "always alive")
#    makes the next start abort with "another instance is already running".
#    Only one litmus ever runs in this container, so any lock present here is stale.
rm -f /run/litmus.pid

# 4b) mDNS for Home Assistant auto-discovery (_litmus-nvr._tcp — Settings › Integrations › Home Assistant in Litmus).
#     The controller publishes through avahi (avahi-publish-service over D-Bus). Three cases, as the Homebridge image (ENABLE_AVAHI)
#     and Scrypted (host avahi socket) do it:
#       · the host's avahi is mounted (/var/run/dbus + /var/run/avahi-daemon/socket) → use it, start nothing here
#       · LITMUS_AVAHI=0 → no advertising (add Litmus in Home Assistant by its address)
#       · otherwise → start dbus + avahi-daemon in the container. With host networking and an avahi-daemon already on the host,
#         set LITMUS_AVAHI=0 or mount the host socket instead (two responders on one host make mDNS unreliable).
#     A container restart keeps /run, so the socket our own avahi left last time is still there — a marker we leave in that
#     directory tells it from a mounted host socket (a host mount hides the marker). Without it a restarted container took its
#     own dead socket for the host's, started nothing and stopped advertising for good.
AVAHI_OWN=/var/run/avahi-daemon/.litmus-started
if [ -e "$AVAHI_OWN" ]; then
    rm -f /var/run/avahi-daemon/socket /run/dbus/system_bus_socket "$AVAHI_OWN"   # both ours (left by the last start)
fi
if [ -S /var/run/avahi-daemon/socket ]; then
    echo "[entrypoint] mDNS: using the host's avahi-daemon"
elif [ "${LITMUS_AVAHI:-1}" = "1" ] && command -v avahi-daemon >/dev/null 2>&1; then
    mkdir -p /run/dbus /var/run/avahi-daemon
    rm -f /run/dbus/pid /run/avahi-daemon/pid /var/run/avahi-daemon/pid
    if dbus-daemon --system --fork 2>/dev/null; then
        # The container's hostname is often a random id — publish under it anyway (Litmus's own name is in the service name).
        avahi-daemon --daemonize --no-chroot --no-drop-root 2>/dev/null \
            && touch "$AVAHI_OWN" \
            && echo "[entrypoint] mDNS: avahi-daemon started in the container" \
            || echo "[entrypoint] WARN: avahi-daemon failed to start — Home Assistant will not find Litmus by itself (add it by address)"
    else
        echo "[entrypoint] WARN: dbus failed to start — no mDNS (add Litmus in Home Assistant by its address)"
    fi
else
    echo "[entrypoint] mDNS: off (LITMUS_AVAHI=0)"
fi

# 5) Mirror litmus's file log to the container stdout so `docker logs` works.
#    (litmus logs to /var/log/litmus/log.txt by default.) tail -F retries until
#    the file appears and follows rotation. Opt out with LITMUS_LOG_STDOUT=0.
if [ "${LITMUS_LOG_STDOUT:-1}" = "1" ]; then
    tail -n0 -F /var/log/litmus/log.txt 2>/dev/null &
fi

# 6) Run litmus as PID 1.
echo "[entrypoint] exec litmus ..."
exec /usr/bin/litmus/litmus
