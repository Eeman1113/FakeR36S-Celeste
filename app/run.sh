#!/bin/sh
# Celeste launcher for FakeR36S-OS.
#
# POSIX sh on purpose: the device has no bash and no python3, so none of the
# usual PortMaster launcher idioms are available here.
set -u

PORT=$(cd "$(dirname "$0")" && pwd)
GAME="$PORT/gamedata"
LOG="$PORT/log.txt"
APPCTL=/usr/local/bin/appctl

# The board has no RTC, so date() reports the same instant every boot and two runs
# can produce byte-identical logs. A counter plus uptime makes each run tellable
# apart. say() flushes as it goes because an abrupt power cut on FAT32 discards
# whatever the filesystem has not committed, which is how a whole run's log was
# lost once already.
COUNT_FILE="$PORT/.runcount"
RUN=$(( $(cat "$COUNT_FILE" 2>/dev/null || echo 0) + 1 ))
echo "$RUN" > "$COUNT_FILE" 2>/dev/null || true
say() { echo "$@"; sync 2>/dev/null || true; }

# ---- stage 1: hand off to appd ------------------------------------------
# EmulationStation holds 100-200 MB, which matters a lot on a 512 MB board, but
# this script cannot free it by itself: run.sh is started BY EmulationStation and
# so lives in the launcher cgroup that `appctl stop` kills. Calling it from here
# takes this script down mid-launch, which is exactly what happened -- the log
# ended on "Stopping appd" and Celeste never started. appctl's own header warns
# about this.
#
# The daemon is the only thing allowed to do that kill. launch-application asks
# it to stop the launcher and start us again in the application cgroup, and when
# the game exits its on_exit handler brings EmulationStation back unprompted, so
# there is nothing to restore on the way out either.
if [ "${1:-}" != --stage2 ]; then
    {
        echo "=== Celeste run #$RUN  uptime=$(cut -d" " -f1 /proc/uptime 2>/dev/null)s  $(date) ==="
        if [ ! -f "$GAME/Celeste.exe" ]; then
            echo "!! no Celeste.exe in $GAME -- see gamedata/README-FIRST.txt"
            exit 1
        fi
    } > "$LOG" 2>&1
    [ -f "$GAME/Celeste.exe" ] || exit 1

    # Closing EmulationStation is worth 100-200 MB on a 512 MB board, but only appd
    # may do it: run.sh is started BY EmulationStation and lives in the launcher
    # cgroup, so calling `appctl stop` here kills this script mid-launch.
    #
    # appctl has to go through doas, like every Tools entry does. As player it can't
    # signal root's daemon (kill -0 gets EPERM), so a plain `appctl status` always
    # says "not running" even when appd is up, and we used to launch in place with
    # EmulationStation still resident. The in-place path stays as a fallback for a
    # system where appd really is down.
    #
    # The redirect belongs inside the command string: appd runs the app with stdout
    # pointed at a tmpfs log under /dev/shm, which does not survive a power cut.
    if doas "$APPCTL" status 2>/dev/null | grep -q "appd: running"; then
        say "-- handing off to appd so EmulationStation can be closed" >> "$LOG"
        exec doas "$APPCTL" launch-application "$PORT/run.sh --stage2 >>$PORT/log.txt 2>&1"
    fi

    say "-- appd is not running; launching in place" >> "$LOG"
    echo "   EmulationStation stays up, so ~150 MB less memory is available" >> "$LOG"
    exec >> "$LOG" 2>&1
fi

# ---- stage 2: we are the application now --------------------------------
# stdout/stderr are already pointed at the card by the handoff above.
say "-- stage 2 alive: uid=$(id -u 2>/dev/null) pwd=$(pwd) shell=${0}"
say "-- running in the application cgroup"

# Full clocks. The battery-saver profile caps at 816 MHz, which is what froze
# FCEUmm; Celeste on two Cortex-A7s has nothing to spare.
doas /usr/local/bin/cpuprofile max 2>/dev/null || true

MONODIR="$PORT/mono"
export LD_LIBRARY_PATH="$PORT/libs:$MONODIR/lib:${LD_LIBRARY_PATH:-}"
export PATH="$MONODIR/bin:$PATH"
export MONO_PATH="$GAME"
export MONO_CFG_DIR="$MONODIR/etc"

# Mono on two A7s: the default SGen nursery thrashes, so a smaller one with
# cheaper, more frequent collections keeps frame times flatter.
export MONO_GC_PARAMS="nursery-size=2m,soft-heap-limit=300m"
export MONO_THREADS_PER_CPU=1

# Renderer: FNA3D wants desktop GL 2.1. Lima can draw it but the OS ships no
# libGL.so.1, so the port carries gl4es and that talks to the system GLES 2.0.
# Deliberately no FNA3D_OPENGL_FORCE_ES3: Lima has no GLES 3.0 at all.
export FNA3D_OPENGL_FORCE_VBO_DISCARD=1
export FNA3D_DISABLE_LATEBINDING=1
export SDL_VIDEODRIVER=kmsdrm
export SDL_AUDIODRIVER=alsa
export SDL_VIDEO_GL_DRIVER="$PORT/libs/libGL.so.1"
export LIBGL_ES=2
export LIBGL_GL=21
export LIBGL_NPOT=2
export LIBGL_MIPMAP=3
export LIBGL_BATCH=10
export LIBGL_NOBANNER=1
export LIBGL_SILENTSTUB=1

# Texture shrinking (our FNA3D patch, native/fna3d). Without it the main menu's ~550 MB of
# atlases can't fit: GPU memory on Lima is RAM that swap can't touch. Every texture of
# 512x512 or more is stored at a third of its width and height (a ninth of the memory).
# That is 1080p art, and this 640x480 screen shows 1080p at exactly a third, so nothing
# is lost on screen. Two exceptions, recognised by a hash of their first 64 KB of pixels:
#   KEEP    the Gameplay atlas, pixel art drawn 1:1, stays full size and sharp
#   GENTLE  the main menu mountain's 3D textures (terrain, buildings, sky, fog, moon), only
#           halved, because the camera moves in close on them
export FNA3D_SHRINK_MIN_PIXELS=262144
export FNA3D_SHRINK_FACTOR=3
export FNA3D_SHRINK_KEEP=c15088fd8d3dd588
export FNA3D_SHRINK_GENTLE=0fc4a87555c2d006,f68ad3ca7e25c34f,9a648f1ce3903b76,4c7b379a3b92ffc1,dac2f1531af37153,d4768f981af719c6,4a7bdd495c15d967,ca2588248fedc80d,003ff25097a47132,f334c9a4d71dc9f9,1c3d12384be69d23,382a19acbd3344a5
export FNA3D_SHRINK_LOG=1

export XDG_DATA_HOME="$PORT/savedata"
mkdir -p "$PORT/savedata/Celeste"

cd "$GAME"

# ---- FMOD's executable-stack flag ------------------------------------------
# FMOD 1.10's armhf libfmod.so.10 marks its stack executable (GNU_STACK RWE), as old
# assembler objects did by default. Since glibc 2.41, dlopen refuses such a library, and
# Mono reports it as "DllNotFoundException: libfmodstudio.so.10" even though the file is
# right there. FMOD never runs code on its stack, so clear the X bit in the header, once.
# POSIX sh and busybox od/dd only: the device has no python.
clear_execstack() {   # <32-bit little-endian ELF>
    f=$1
    [ "$(od -An -c -N4 "$f" 2>/dev/null | tr -d ' ')" = "177ELF" ] || return 0
    phoff=$(od -An -tu4 -j 28 -N4 "$f" | tr -d ' ')
    phnum=$(od -An -tu2 -j 44 -N2 "$f" | tr -d ' ')
    i=0
    while [ "$i" -lt "$phnum" ]; do
        o=$((phoff + i * 32))
        if [ "$(od -An -tu4 -j "$o" -N4 "$f" | tr -d ' ')" = 1685382481 ]; then   # PT_GNU_STACK
            fl=$(od -An -tu1 -j $((o + 24)) -N1 "$f" | tr -d ' ')
            if [ $((fl % 2)) = 1 ]; then
                printf "\\$(printf %03o $((fl - 1)))" | dd of="$f" bs=1 seek=$((o + 24)) conv=notrunc 2>/dev/null \
                    && say "-- cleared the executable-stack flag on ${f##*/}"
            fi
        fi
        i=$((i + 1))
    done
}
for so in "$PORT"/libs/libfmod*.so*; do [ -f "$so" ] && clear_execstack "$so"; done

# ---- the game's bundled BCL must not shadow the runtime's ----------------
# Celeste ships the mscorlib and System.* it was packaged with in 2021. Mono 6.8
# refuses them outright:
#
#   Corlib not in sync with this runtime: expected corlib string (ABB721D6-...)
#   Loaded from: .../gamedata/mscorlib.dll
#
# MONO_PATH points at gamedata, so those win over the runtime's own unless they
# are not there at all. Moved rather than deleted, so the player's copy survives
# and CELESTE_BUNDLED_BCL=1 puts it back.
BCL_ASIDE="$PORT/bcl-bundled"
if [ "${CELESTE_BUNDLED_BCL:-0}" = 1 ]; then
    [ -d "$BCL_ASIDE" ] && cp -a "$BCL_ASIDE/." "$GAME/" 2>/dev/null || true
    echo "-- using the game's bundled BCL on request"
else
    mkdir -p "$BCL_ASIDE"
    moved=0
    for f in "$GAME"/mscorlib.dll "$GAME"/System*.dll "$GAME"/Mono.*.dll; do
        [ -e "$f" ] || continue
        mv -f "$f" "$BCL_ASIDE/" 2>/dev/null && moved=$((moved + 1))
    done
    [ "$moved" -gt 0 ] && say "-- moved $moved bundled BCL assemblies aside; using Mono 6.8's own"
    # FNA.dll, FNA3D.dll, Celeste.exe and Celeste.Content.dll deliberately stay:
    # the native libFNA3D is pinned to the release that matches them.
fi

# macOS leaves AppleDouble stubs on FAT32 cards and FNA opens them as content.
find "$GAME" -name '._*' -delete 2>/dev/null || true

# Hand back the page cache before a 1.1 GB content load. Harmless if it fails:
# without appd, EmulationStation is still resident and we need every MB.
sync
doas sh -c 'echo 3 > /proc/sys/vm/drop_caches' 2>/dev/null || true

say "-- memory available at launch:"
free -m 2>/dev/null | sed 's/^/   /'
sync 2>/dev/null || true

MONO_BIN=$(command -v mono-sgen || command -v mono)
say "-- mono: $MONO_BIN"
# Memory every 2 s while it runs, so a kill shows where the peak was (RAM used, available, swap used).
( while sleep 2; do
      free -m 2>/dev/null | awk '/^Mem:/ {u = $3; a = $7} /^Swap:/ {s = $3}
          END {printf "-- mem used=%sM avail=%sM swap=%sM\n", u, a, s}'
  done >> "$LOG" ) &
MEMLOG=$!

say "-- starting Celeste; if this is the last line, it died without a word"
"$MONO_BIN" Celeste.exe "$@"
RC=$?
kill "$MEMLOG" 2>/dev/null
say "-- Celeste exited rc=$RC"
# 137 is SIGKILL, almost always the OOM killer: keep the kernel's account of it
[ "$RC" = 137 ] && dmesg 2>/dev/null | grep -iE -A2 "out of memory|oom|killed process" | tail -n 12
sync 2>/dev/null || true

doas /usr/local/bin/cpuprofile normal 2>/dev/null || true
# No appctl start here: appd's on_exit handler returns to the launcher by itself.
exit $RC
