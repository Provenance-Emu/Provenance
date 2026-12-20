#!/bin/bash
# Build arm64 Mac dependencies of Buildbot ARMSX2 and Cemu without Homebrew linkage.
set -euo pipefail
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
lock="$(cd "$(dirname "$0")" && pwd)/catalyst-deps.lock"
mkdir -p "$1"
cd "$1"
prefix="$PWD/install"
export MACOSX_DEPLOYMENT_TARGET=14.0
export SDKROOT="$(xcrun --sdk macosx --show-sdk-path)"
unset CFLAGS CXXFLAGS LDFLAGS CPPFLAGS ARCHS CC CXX
export PKG_CONFIG_LIBDIR="$prefix/lib/pkgconfig"
unset PKG_CONFIG_PATH
mkdir -p src
while read -r name url hash; do
    archive="src/$name.tgz"
    if ! echo "$hash  $archive" | shasum -a 256 -c - >/dev/null 2>&1; then
        curl -fsSL --retry 3 --max-time 600 "$url" -o "$archive"
    fi
    echo "$hash  $archive" | shasum -a 256 -c -
    mkdir -p "src/$name"
    tar xf "$archive" -C "src/$name" --strip-components=1
done < "$lock"
build() {
    local project="$1"
    shift
    cmake -S "src/$project" -B "build/$project" -DCMAKE_BUILD_TYPE=Release \
        -DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_INSTALL_PREFIX="$prefix" -DCMAKE_PREFIX_PATH="$prefix" \
        -DCMAKE_IGNORE_PREFIX_PATH="/opt/homebrew;/usr/local" -DCMAKE_INSTALL_NAME_DIR=@rpath \
        -DCMAKE_SHARED_LINKER_FLAGS=-Wl,-headerpad_max_install_names -DBUILD_SHARED_LIBS=ON -DBUILD_TESTING=OFF "$@"
    cmake --build "build/$project" --parallel 5
    cmake --install "build/$project"
}
(cd src/libusb && ac_cv_func_pipe2=no ./configure --disable-static --prefix="$prefix" LDFLAGS=-Wl,-headerpad_max_install_names && make -j5 install)
build plutovg -DPLUTOVG_BUILD_EXAMPLES=OFF
build plutosvg -DPLUTOSVG_BUILD_EXAMPLES=OFF -DPLUTOSVG_ENABLE_FREETYPE=OFF
build libpng -DPNG_TESTS=OFF -DPNG_TOOLS=OFF -DPNG_STATIC=OFF
build freetype -DFT_DISABLE_BZIP2=ON -DFT_DISABLE_HARFBUZZ=ON -DFT_DISABLE_BROTLI=ON -DFT_DISABLE_PNG=ON
build lz4/build/cmake -DLZ4_BUILD_CLI=OFF
build zstd/build/cmake -DZSTD_BUILD_PROGRAMS=OFF -DZSTD_BUILD_STATIC=OFF
build webp -DWEBP_BUILD_ANIM_UTILS=OFF -DWEBP_BUILD_CWEBP=OFF -DWEBP_BUILD_DWEBP=OFF -DWEBP_BUILD_EXTRAS=OFF \
    -DWEBP_BUILD_GIF2WEBP=OFF -DWEBP_BUILD_IMG2WEBP=OFF -DWEBP_BUILD_VWEBP=OFF -DWEBP_BUILD_WEBPINFO=OFF -DWEBP_BUILD_WEBPMUX=OFF
build jpeg-turbo -DENABLE_STATIC=OFF -DWITH_TURBOJPEG=OFF -DWITH_TOOLS=OFF -DWITH_TESTS=OFF
build sdl3 -DSDL_TEST_LIBRARY=OFF -DSDL_TESTS=OFF -DSDL_HIDAPI_LIBUSB=OFF
