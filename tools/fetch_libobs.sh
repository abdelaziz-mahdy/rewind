#!/usr/bin/env bash
# Build a minimal libobs + capture/encode plugins for Rewind, pinned + cached.
# Result lands in native/third_party/obs/ (git-ignored). Idempotent: skips
# work when the stamp file matches OBS_TAG + build arch + deps version.
#
# macOS only for now (Windows lands in a later task). Requires full Xcode.app
# (not just Command Line Tools) — the pinned obs-studio tree hard-requires
# the Xcode CMake generator on macOS (cmake/macos/compilerconfig.cmake) — plus
# cmake, git, and python3 (used to patch the vendored obs-studio CMake files).
# Everything else (FFmpeg, SIMDe, ...) is fetched automatically by
# obs-studio's own CMake build-dependency system.
set -euo pipefail

OBS_TAG="${OBS_TAG:-32.1.2}"
# Deps version obs-studio's own CMake fetches for this tag, per its
# CMakePresets.json (`dependencies.prebuilt.version`). This is *not*
# independently tunable: it's a fact about OBS_TAG, not a separate knob, and
# the CMake patches below already assert (loudly) that this tag's source
# tree matches what they expect. If you bump OBS_TAG, re-derive this from
# that tag's CMakePresets.json and update it here.
DEPS_VERSION="2025-08-23"

# Bumped whenever the source patches or the assembled-output recipe below
# change (e.g. adding/removing a plugin) — neither OBS_TAG, arch, nor
# DEPS_VERSION alone captures "what this script does to the source", so
# without this a warm work dir or a matching stamp from an older recipe
# would be reused/short-circuited onto stale output.
#   1: initial cut -- mac-capture, obs-ffmpeg, coreaudio-encoder
#   2: + mac-videotoolbox (H.264 hardware encoder; without it there is no
#      macOS-capable video encoder in the SDK and clip saving fails)
#   3: + obs-filters (compressor/limiter/noise suppression for the mic
#      chain; without it obs_source_create_private() silently returns inert
#      placeholder sources and mic auto-leveling does nothing)
#   4: + mac-capture source patch -- ScreenCaptureKit frames at canvas size
#      in 8-bit BGRA (Patch 4/5 below)
#   5: + mac-capture source patch -- a target opened after Rewind can be
#      captured (Patch 5/5 below)
RECIPE_VERSION="5"

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$ROOT/native/third_party/obs"
WORK="$ROOT/native/third_party/work"
SRC="$WORK/obs-studio"
SRC_TMP="$WORK/.obs-studio.tmp"
CLONE_TAG_MARKER="$WORK/.obs_tag"
BUILD="$WORK/build"
INSTALL="$WORK/install"
STAMP="$OUT/.stamp"

BUILD_ARCH="${CMAKE_OSX_ARCHITECTURES:-$(uname -m)}"
JOBS="${JOBS:-$(sysctl -n hw.ncpu)}"

# Stamp encodes everything that changes what ends up in $OUT: the pinned tag,
# the build architecture, the deps version, and the recipe version. Any of
# those changing must invalidate the cache rather than short-circuit onto
# stale/wrong-arch/wrong-plugin-set bits.
STAMP_VALUE="${OBS_TAG} arch=${BUILD_ARCH} deps=${DEPS_VERSION} recipe=${RECIPE_VERSION}"

[[ -f "$STAMP" && "$(cat "$STAMP")" == "$STAMP_VALUE" ]] && {
  echo "libobs $OBS_TAG ($BUILD_ARCH) already present in $OUT"
  exit 0
}

# --- Prereqs ---------------------------------------------------------------
command -v cmake >/dev/null 2>&1 || {
  echo "ERROR: cmake not found. Install with: brew install cmake" >&2
  exit 1
}
command -v git >/dev/null 2>&1 || {
  echo "ERROR: git not found." >&2
  exit 1
}
command -v python3 >/dev/null 2>&1 || {
  echo "ERROR: python3 not found (used to patch the vendored obs-studio CMake" >&2
  echo "  files). Install with: brew install python3, or install the Xcode" >&2
  echo "  Command Line Tools, which bundle one." >&2
  exit 1
}
if ! xcode-select -p >/dev/null 2>&1 || ! xcodebuild -version >/dev/null 2>&1; then
  echo "ERROR: full Xcode.app is required (not just the Command Line Tools)." >&2
  echo "  The pinned obs-studio tree refuses any CMake generator other than" >&2
  echo "  Xcode on macOS. Install Xcode from the App Store, then run:" >&2
  echo "    sudo xcode-select -s /Applications/Xcode.app" >&2
  exit 1
fi

mkdir -p "$WORK"

# --- 1) Clone obs-studio at the pinned tag, then patch it for a minimal build.
#
# Clone+patch is atomic: it happens entirely in a scratch dir ($SRC_TMP) that
# only gets moved into place ($SRC) once every patch has succeeded. A run
# that dies mid-clone or mid-patch leaves $SRC_TMP behind but never touches
# $SRC, so the next run's guard below sees $SRC missing/stale and redoes the
# whole thing cleanly — no manual `rm -rf` required.
#
# $CLONE_TAG_MARKER records which OBS_TAG + RECIPE_VERSION $SRC was actually
# cloned+patched with. A warm work dir with a *different* OBS_TAG, a *different*
# RECIPE_VERSION (e.g. this script grew another plugin), or no marker at all
# (e.g. a checkout left by an older version of this script) must not be
# reused — it would silently rebuild stale/mismatched source and then stamp
# it as current.
CLONE_MARKER_VALUE="${OBS_TAG} recipe=${RECIPE_VERSION}"
NEED_CLONE=1
if [[ -d "$SRC" && -f "$CLONE_TAG_MARKER" && "$(cat "$CLONE_TAG_MARKER")" == "$CLONE_MARKER_VALUE" ]]; then
  NEED_CLONE=0
fi

if [[ "$NEED_CLONE" == "1" ]]; then
  echo "Cloning obs-studio @ $OBS_TAG ..."
  rm -rf "$SRC" "$SRC_TMP" "$BUILD" "$INSTALL" "$CLONE_TAG_MARKER"
  git clone --depth 1 --branch "$OBS_TAG" https://github.com/obsproject/obs-studio.git "$SRC_TMP"

  # Patch 1/5: replace plugins/CMakeLists.txt with an allow-list.
  #
  # Upstream unconditionally calls check_obs_browser()/check_obs_websocket(),
  # which FATAL_ERROR unless the obs-browser/obs-websocket git submodules are
  # checked out, and it builds every other plugin too — several need SDKs we
  # don't have (AJA, DeckLink, libvlc, fdk-aac). Rewind only ships capture +
  # encode, so replace the file with just the modules Rewind uses: capture
  # (mac-capture), the H.264 hardware encoder (mac-videotoolbox — without it
  # there is no macOS-capable video encoder anywhere in this SDK and clip
  # saving fails), CoreAudio encoding (coreaudio-encoder), and muxing/output
  # (obs-ffmpeg).
  cat > "$SRC_TMP/plugins/CMakeLists.txt" << 'EOF'
cmake_minimum_required(VERSION 3.28...3.30)

# --- Rewind: patched by tools/fetch_libobs.sh ---
# Upstream builds every plugin (and unconditionally requires the obs-browser /
# obs-websocket git submodules to be checked out). Rewind only needs capture +
# encode + mic audio filters, so this file is replaced at fetch time with an
# allow-list of the modules we actually ship: mac-capture, mac-videotoolbox,
# obs-ffmpeg, coreaudio-encoder, obs-filters.

option(ENABLE_PLUGINS "Enable building OBS plugins" ON)

if(NOT ENABLE_PLUGINS)
  set_property(GLOBAL APPEND PROPERTY OBS_FEATURES_DISABLED "Plugin Support")
  return()
endif()

set_property(GLOBAL APPEND PROPERTY OBS_FEATURES_ENABLED "Plugin Support")

add_obs_plugin(coreaudio-encoder PLATFORMS WINDOWS MACOS)
add_obs_plugin(mac-capture PLATFORMS MACOS)
add_obs_plugin(mac-videotoolbox PLATFORMS MACOS)
add_obs_plugin(obs-ffmpeg)
add_obs_plugin(obs-filters)
EOF

  # Patch 2/5: skip the Qt6 prebuilt download.
  #
  # obs-studio's dependency fetcher (cmake/macos/buildspec.cmake) always
  # fetches prebuilt+qt6+cef regardless of ENABLE_FRONTEND — Qt6 is several
  # hundred MB we never link against since Rewind has no Qt UI.
  python3 - "$SRC_TMP/cmake/macos/buildspec.cmake" << 'PY'
import sys
path = sys.argv[1]
text = open(path).read()
old = "  set(dependencies_list prebuilt qt6 cef)"
new = (
    "  # Rewind: skip the Qt6 prebuilt fetch (several hundred MB) -- we never\n"
    "  # build ENABLE_FRONTEND, so nothing links against Qt6.\n"
    "  if(ENABLE_FRONTEND)\n"
    "    set(dependencies_list prebuilt qt6 cef)\n"
    "  else()\n"
    "    set(dependencies_list prebuilt cef)\n"
    "  endif()"
)
assert old in text, "buildspec.cmake shape changed upstream; update tools/fetch_libobs.sh"
open(path, "w").write(text.replace(old, new, 1))
PY

  # Patch 3/5: skip libobs-metal.
  #
  # It's Swift, and this tree doesn't wire up enable_language(Swift) for the
  # Xcode generator, so it fails with "CMake can not determine linker
  # language". Rewind is a headless replay-buffer capturer (no on-screen
  # render path), so the OpenGL renderer already enabled is sufficient.
  python3 - "$SRC_TMP/CMakeLists.txt" << 'PY'
import sys
path = sys.argv[1]
text = open(path).read()
old = "if(OS_MACOS)\n  add_subdirectory(libobs-metal)\nendif()"
new = (
    "# Rewind: libobs-metal is Swift and needs enable_language(Swift), which\n"
    "# this tree doesn't wire up for the Xcode generator. Rewind is headless\n"
    "# (no on-screen render path), so OpenGL alone is sufficient -- skip Metal.\n"
    "option(ENABLE_METAL \"Enable Metal renderer (macOS)\" OFF)\n"
    "if(OS_MACOS AND ENABLE_METAL)\n"
    "  add_subdirectory(libobs-metal)\n"
    "endif()"
)
assert old in text, "root CMakeLists.txt shape changed upstream; update tools/fetch_libobs.sh"
open(path, "w").write(text.replace(old, new, 1))
PY

  # Patch 4/5: deliver ScreenCaptureKit frames at canvas size, in 8-bit BGRA.
  #
  # Upstream hard-codes the display/application stream to the display's full
  # pixel size and to the 10-bit `l10r` format, and exposes no setting for
  # either: OBS keeps Retina detail and P3 colour for users who composite
  # sources on a canvas of any size (obsproject/obs-studio#10636, #7497).
  # Rewind's canvas is capped (1080p by default) and records SDR, so that
  # detail and gamut are discarded one step later anyway. Meanwhile every
  # frame (3024x1964 x 4 bytes, ~66 fps on a 14" MacBook Pro) crosses
  # WindowServer and the GPU — measured at ~27% rewind CPU during capture.
  # Window streams size themselves from the window: see Patch 5/5.
  # BGRA renders through the same DrawD65P3 path as l10r (sampled without
  # sRGB decode, see libobs-opengl device_load_texture), so colour is
  # unchanged; HDR canvases keep l10r.
  python3 - "$SRC_TMP/plugins/mac-capture/mac-sck-video-capture.m" << 'PY'
import sys
path = sys.argv[1]
text = open(path).read()

old_info = "    struct obs_video_info video_info;\n    bool hasVideoInfo = obs_get_video_info(&video_info);\n"
new_info = old_info + (
    "\n"
    "    /* Rewind: scale the stream down to fit the canvas (never up). */\n"
    "    if (hasVideoInfo && sc->capture_type != ScreenCaptureWindowStream) {\n"
    "        double src_w = (double) [sc->stream_properties width];\n"
    "        double src_h = (double) [sc->stream_properties height];\n"
    "        if (src_w > 0 && src_h > 0) {\n"
    "            double scale = fmin(video_info.base_width / src_w, video_info.base_height / src_h);\n"
    "            if (scale < 1.0) {\n"
    "                [sc->stream_properties setWidth:((size_t) (src_w * scale)) & ~(size_t) 1];\n"
    "                [sc->stream_properties setHeight:((size_t) (src_h * scale)) & ~(size_t) 1];\n"
    "            }\n"
    "        }\n"
    "    }\n"
)
assert text.count(old_info) == 1, "mac-sck-video-capture.m video_info shape changed upstream; update tools/fetch_libobs.sh"
text = text.replace(old_info, new_info, 1)

old_fmt = "    [sc->stream_properties setPixelFormat:l10r_type];\n"
new_fmt = (
    "    /* Rewind: 8-bit BGRA unless the canvas is HDR. */\n"
    "    bool rewind_hdr = hasVideoInfo &&\n"
    "                      (video_info.colorspace == VIDEO_CS_2100_PQ || video_info.colorspace == VIDEO_CS_2100_HLG);\n"
    "    [sc->stream_properties setPixelFormat:rewind_hdr ? l10r_type : kCVPixelFormatType_32BGRA];\n"
)
assert text.count(old_fmt) == 1, "mac-sck-video-capture.m pixel-format shape changed upstream; update tools/fetch_libobs.sh"
text = text.replace(old_fmt, new_fmt, 1)
open(path, "w").write(text)
PY

  # Patch 5/5: capture windows and apps that opened after Rewind did.
  #
  # Upstream asks ScreenCaptureKit for the shareable windows/apps when the
  # source is created, and after that only when its properties dialog opens.
  # Rewind has no such dialog: it creates one source at launch and re-aims it
  # with obs_source_update(). Every game started later was therefore missing
  # from the list -- "Invalid target window ID" for a live window, an empty
  # filter for a live app -- and recorded black. Refresh the list on every
  # update. The wait sits before obs_enter_graphics() so the enumeration
  # never stalls the compositor.
  #
  # Window streams also resize themselves to the window's full pixel size
  # after the first frame; fit that to the canvas like Patch 4/5 does.
  python3 - "$SRC_TMP/plugins/mac-capture" << 'PY'
import sys

def patch(name, old, new):
    path = sys.argv[1] + "/" + name
    text = open(path).read()
    assert text.count(old) == 1, name + " shape changed upstream; update tools/fetch_libobs.sh"
    open(path, "w").write(text.replace(old, new, 1))

patch(
    "mac-sck-video-capture.m",
    "    obs_enter_graphics();\n\n    destroy_screen_stream(sc);\n"
    "    sc->capture_type = capture_type;\n",
    "    /* Rewind: the target may have opened after the list was last read. */\n"
    "    screen_capture_build_content_list(sc, capture_type == ScreenCaptureDisplayStream);\n"
    "    os_sem_wait(sc->shareable_content_available);\n"
    "    os_sem_post(sc->shareable_content_available);\n"
    "\n"
    "    obs_enter_graphics();\n\n    destroy_screen_stream(sc);\n"
    "    sc->capture_type = capture_type;\n",
)
# A failed refresh must leave an empty list, not a pointer to the freed one.
patch(
    "mac-sck-common.m",
    "    [sc->shareable_content release];\n",
    "    [sc->shareable_content release];\n    sc->shareable_content = nil;\n",
)
patch(
    "mac-sck-common.m",
    "                window_rect.size.height = content_rect.size.height / points_to_pixels * scale_factor;\n",
    "                window_rect.size.height = content_rect.size.height / points_to_pixels * scale_factor;\n"
    "\n"
    "                /* Rewind: scale the stream down to fit the canvas (never up). */\n"
    "                struct obs_video_info video_info;\n"
    "                if (window_rect.size.width > 0 && window_rect.size.height > 0 && obs_get_video_info(&video_info)) {\n"
    "                    double scale = fmin(1.0, fmin(video_info.base_width / window_rect.size.width,\n"
    "                                                  video_info.base_height / window_rect.size.height));\n"
    "                    window_rect.size.width = (double) (((size_t) (window_rect.size.width * scale)) & ~(size_t) 1);\n"
    "                    window_rect.size.height = (double) (((size_t) (window_rect.size.height * scale)) & ~(size_t) 1);\n"
    "                }\n",
)
PY

  mv "$SRC_TMP" "$SRC"
  echo "$CLONE_MARKER_VALUE" > "$CLONE_TAG_MARKER"
fi

# --- 2) Configure: libobs + only the modules Rewind needs. No UI, no browser,
#        no scripting, no Metal. Xcode generator is mandatory on macOS for
#        this tree (see prereq check above).
cmake -S "$SRC" -B "$BUILD" -G Xcode \
  -DCMAKE_OSX_ARCHITECTURES="$BUILD_ARCH" \
  -DCMAKE_OSX_DEPLOYMENT_TARGET=12.0 \
  -DENABLE_FRONTEND=OFF \
  -DENABLE_SCRIPTING=OFF \
  -DENABLE_BROWSER=OFF \
  -DENABLE_METAL=OFF \
  -DENABLE_HEVC=ON \
  -DCMAKE_COMPILE_WARNING_AS_ERROR=OFF \
  -DCMAKE_INSTALL_PREFIX="$INSTALL"

cmake --build "$BUILD" --config RelWithDebInfo -- -jobs "$JOBS"

# libobs is the only target with CMake install() rules in this tree (plugins
# are Xcode-bundle MODULE targets normally copied into the obs-studio.app by
# the frontend build, which we don't build). The rules are EXCLUDE_FROM_ALL
# (component "Development"), so they must be requested explicitly.
cmake --install "$BUILD" --config RelWithDebInfo --component Development

# --- 3) Lay out what Rewind consumes -------------------------------------
rm -rf "$OUT"
mkdir -p "$OUT/include" "$OUT/lib" "$OUT/obs-plugins" "$OUT/data/libobs" "$OUT/data/obs-plugins"

DEPS_DIR="$SRC/.deps/obs-deps-${DEPS_VERSION}-universal"

# include/: flatten framework headers so `obs.h` is directly reachable, plus
# the SIMDe headers obs.h's SSE shims pull in.
rsync -a "$INSTALL/Frameworks/libobs.framework/Headers/" "$OUT/include/"
rsync -a "$DEPS_DIR/include/simde" "$OUT/include/"

# lib/: libobs stays a real .framework (plugins link @rpath/libobs.framework/...,
# flattening it would break their load commands -- Task 9/10 decide the final
# app-bundle rpath layout), libobs-opengl, and the FFmpeg/x264/mbedTLS/rist/srt
# dylibs obs-ffmpeg links against transitively.
rsync -a "$INSTALL/Frameworks/libobs.framework" "$OUT/lib/"
cp "$BUILD/libobs-opengl/RelWithDebInfo/libobs-opengl.dylib" "$OUT/lib/"
rsync -a \
  "$DEPS_DIR"/lib/libavcodec* "$DEPS_DIR"/lib/libavdevice* "$DEPS_DIR"/lib/libavfilter* \
  "$DEPS_DIR"/lib/libavformat* "$DEPS_DIR"/lib/libavutil* "$DEPS_DIR"/lib/libswresample* \
  "$DEPS_DIR"/lib/libswscale* "$DEPS_DIR"/lib/librist* "$DEPS_DIR"/lib/libsrt* \
  "$DEPS_DIR"/lib/libx264* "$DEPS_DIR"/lib/libmbedcrypto* "$DEPS_DIR"/lib/libmbedtls* \
  "$DEPS_DIR"/lib/libmbedx509* \
  "$OUT/lib/"

# obs-plugins/: the plugin bundles (built as .plugin bundles, not flat .so)
cp -R "$BUILD/plugins/mac-capture/RelWithDebInfo/mac-capture.plugin" "$OUT/obs-plugins/"
cp -R "$BUILD/plugins/mac-videotoolbox/RelWithDebInfo/mac-videotoolbox.plugin" "$OUT/obs-plugins/"
cp -R "$BUILD/plugins/obs-ffmpeg/RelWithDebInfo/obs-ffmpeg.plugin" "$OUT/obs-plugins/"
cp -R "$BUILD/plugins/coreaudio-encoder/RelWithDebInfo/coreaudio-encoder.plugin" "$OUT/obs-plugins/"
cp -R "$BUILD/plugins/obs-filters/RelWithDebInfo/obs-filters.plugin" "$OUT/obs-plugins/"

# bin/: the obs-ffmpeg-mux helper. obs-ffmpeg's muxer/replay-buffer SPAWNS
# this standalone executable to write files, resolving it next to the main
# app executable (os_get_executable_path_ptr). Without it, every replay
# save fails with "Failed to create process pipe" and writes nothing.
# tools/bundle_obs_macos.sh copies it into Rewind.app/Contents/MacOS/.
mkdir -p "$OUT/bin"
cp "$BUILD/plugins/obs-ffmpeg/ffmpeg-mux/RelWithDebInfo/obs-ffmpeg-mux" "$OUT/bin/"

# data/: libobs core (effects, locale) + per-plugin data (locale)
rsync -a "$SRC/libobs/data/" "$OUT/data/libobs/"
rsync -a "$SRC/plugins/mac-capture/data/" "$OUT/data/obs-plugins/mac-capture/"
rsync -a "$SRC/plugins/mac-videotoolbox/data/" "$OUT/data/obs-plugins/mac-videotoolbox/"
rsync -a "$SRC/plugins/obs-ffmpeg/data/" "$OUT/data/obs-plugins/obs-ffmpeg/"
rsync -a "$SRC/plugins/coreaudio-encoder/data/" "$OUT/data/obs-plugins/coreaudio-encoder/"
rsync -a "$SRC/plugins/obs-filters/data/" "$OUT/data/obs-plugins/obs-filters/"

echo "$STAMP_VALUE" > "$STAMP"
echo "libobs $OBS_TAG ($BUILD_ARCH) ready in $OUT"
