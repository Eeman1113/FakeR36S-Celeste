# FakeR36S-Celeste

> ✅ **DONE: builds green, v0.0.1 released, ready to install.**
>
> The whole armhf native stack compiles and packages, every shipped binary is
> verified 32-bit ARM, and Mono's runtime, corlib and config tree are asserted
> present. **Not yet run on the hardware**: that part needs you and the device.
> Add the game and FMOD per `gamedata/README-FIRST.txt`, launch, and if it fails,
> `log.txt` plus the two commands under *Diagnosing a failure* tell us which wall
> we hit.

Celeste on the fake R36S (GA36-MB, Allwinner A23), packaged as a port for
[FakeR36S-OS](https://github.com/Eeman1113/FakeR36S-OS).

This is a from-scratch armhf port. The existing PortMaster Celeste is **aarch64 only**
and depends on two things this hardware does not have, so none of it carries over:

| PortMaster's Celeste needs | This device has | What we do instead |
|---|---|---|
| `mono-6.12.0.122-aarch64` | Cortex-A7, ARMv7, 32-bit only | armhf Mono 6.8, unpacked from Debian bookworm |
| `FNA3D_OPENGL_FORCE_ES3=1` | Mali-400: GLES 2.0, **no** GLES 3.0 | desktop GL 2.1 via bundled gl4es |
| ASTC 4x4 texture compression | Mali-400 has no ASTC | nothing yet (see *Known risks*) |

## What actually had to be built

Celeste splits cleanly, and the big half needs no work at all:

**Architecture-neutral, reused untouched (~1.11 GB of 1.2 GB)**: `Celeste.exe`,
`FNA.dll`, `FNA3D.dll`, the bundled Mono BCL, and all of `Content/`. These are
managed CIL and plain data. The game logic already runs on ARM.

**Built here for armhf**: `libSDL2`, `libFNA3D` (MojoShader is static inside it at
this release, so there is no separate `libmojoshader.so`), `libGL` via gl4es, plus an
armhf Mono runtime unpacked from Debian. `libfmod`/`libfmodstudio` come from FMOD's own
official armhf build, which the player downloads (the licence forbids shipping it).

`Celeste.bin.x86` is dropped entirely: it is only MonoKickstart, and we invoke
`mono Celeste.exe` directly.

## Two things that decided the design

**The libc.** The OS is Buildroot and its defconfig names no libc at all, which
normally means uclibc, and Mono cannot use uclibc. But the OMORI port runs here
built against `arm-linux-gnueabihf.2.31`, dynamically linked, so the device has
glibc. Buildroot 2026.08 pins `GLIBC_VERSION = 2.44`, so bookworm's 2.36 is well
below the floor and binaries built here load there.

**The renderer.** FNA3D needs either desktop GL 2.1 or GLES 3.0. Lima has no
GLES 3.0, so the ES3 route every aarch64 port takes is closed. Mesa *does* build
desktop GL (`mesa3d.mk` forces `-Dopengl=true`), but `libGL.so.1` only gets
installed alongside a full X11 stack, because `BR2_PACKAGE_LIBGLVND_DISPATCH_GL`
depends on `BR2_PACKAGE_XORG7`. Rather than drag Xorg into the rootfs, the port
carries its own `libGL.so.1`: **gl4es**, presenting GL 2.1 over the system's
GLES 2.0, found through `LD_LIBRARY_PATH`. Nothing in the OS changes.

## Install

See [INSTALL.md](INSTALL.md). Short version: unzip the release over `HOME`, then
put the game and FMOD's armhf libs in place as `gamedata/README-FIRST.txt` describes.

## Known risks

Honest status: **this is not yet confirmed playable.** The build is sound; the
hardware budget is the open question.

- **RAM.** 512 MB plus 256 MB of zstd zram. Celeste's working set is ~700 MB–1 GB,
  and PortMaster treats 1 GB as the floor. Without ASTC we also lose the texture
  compression that makes it fit elsewhere. `run.sh` stops EmulationStation to claw
  back 100–200 MB. This is the likeliest failure.
  Confirmed on the device: with EmulationStation closed (457 MB available) it gets through
  `GFX LOAD` in 13.5 s and is then OOM-killed. FakeR36S-OS now raises zram to 512 MB and can add a
  swap file on the card: create `HOME/.config/fakers36s/swapfile` containing `512` and reboot.
  `log.txt` records memory every 2 s while the game runs.
- **CPU.** Two Cortex-A7 at ~1.2 GHz, against PortMaster's RK3326 baseline of four
  Cortex-A35 at 1.5 GHz. Expect well under 60 fps, which matters for a precision
  platformer on a fixed timestep.
- **The GL path.** MojoShader emits GLSL 1.20, gl4es rewrites it to ESSL 100, and
  Lima compiles it for Utgard hardware with `mediump`-only fragment precision and
  few varyings. Three translation steps, and the shaders are where it will show.

If RAM is the wall, the next move is an ETC1 + separate-alpha repacker; the
Mali-400-compatible stand-in for ASTC. That is a real project, not a flag.

## Diagnosing a failure

Everything a run produces goes to `ports/celeste/log.txt`. Two readings narrow it
down fast, and the first one settles the biggest open question:

```sh
appctl stop && sleep 2 && free -m     # RAM actually available with ES down
grep -iE "gl|shader|mono|fmod|error|exception" ports/celeste/log.txt | head -40
```

| What you see | What it means |
|---|---|
| Killed, or OOM in `dmesg` | RAM. The expected failure (see *Known risks*) |
| GLSL compile or link errors | the shader chain; try `LIBGL_SHADERNOCLEAN=1`, `LIBGL_GL=15` |
| `TypeLoadException`, missing assembly | BCL mismatch; try `CELESTE_BUNDLED_BCL=1` |
| missing native entry point | the `FNA3D_REF` pin needs moving |
| `libfmod` not found | FMOD's armhf `.so` files are not in `libs/` |
| `DllNotFoundException: libfmodstudio.so.10` with the files present | FMOD 1.10's `libfmod.so.10` asks for an executable stack, which glibc 2.41+ refuses to dlopen; `run.sh` clears that header bit itself on launch |
| Runs but well under 60 fps | expected on two A7s; next step is cutting effects |

Mono's `libmono-native.so` lists `libgssapi_krb5.so.2` as a hard dependency, and
the OS ships no Kerberos at all. The first device run showed that this is not
harmless: the library fails to load, and Celeste dies on its first `File.Exists`
with `DllNotFoundException: .../libmono-native.so`. The port now carries Debian's
armhf `libgssapi_krb5`, `libkrb5`, `libk5crypto`, `libkrb5support`, `libcom_err` and
`libkeyutils` in `mono/lib`, and the build fails if any of them is missing.

## If RAM is the wall

The honest next project, not a flag: an **ETC1 + separate-alpha repacker**, the
Mali-400-compatible stand-in for the ASTC 4x4 compression the aarch64 port relies on.
ETC1 is 4 bpp against 32 bpp uncompressed and Utgard supports it natively; alpha goes
in a second plane since ETC1 has none. Roughly a 4x cut in texture memory, which is
the difference between fitting and not.

## Credits

- [FNA](https://github.com/FNA-XNA/FNA) / [FNA3D](https://github.com/FNA-XNA/FNA3D) by Ethan Lee
- [JohnnyonFlame](https://github.com/JohnnyonFlame): the aarch64 PortMaster Celeste
  this work learned its shape from
- Celeste is by [Maddy Makes Games](https://www.celestegame.com/). Buy it.
