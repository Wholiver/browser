#!/bin/bash
set -euo pipefail

PROJECT_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CEF_DIR="${PROJECT_ROOT}/Vendor/CEF"
EXT_DIR="${PROJECT_ROOT}/Vendor/Extensions"
UBOL_DIR="${EXT_DIR}/ubol"

# Default: Community-built CEF with proprietary_codecs=true, ffmpeg_branding="Chrome", enable_widevine=true
CEF_VERSION="${CEF_VERSION:-158.0.6+g23f1736+chromium-158.0.8127.89}"
CEF_ENCODED_TAG="${CEF_VERSION//+/%2B}"
CEF_ARCHIVE_NAME="cef_binary_${CEF_VERSION}_macosarm64_minimal.tar.bz2"
CEF_DEFAULT_URL="https://github.com/monorepo-labs/dray-cef/releases/download/${CEF_ENCODED_TAG}/${CEF_ARCHIVE_NAME}"
CEF_DEFAULT_SHA256="accd1571b5b1596dd31b2226fa68acf01a56f3a1e76b3edb27c654b579ab224e"

# Official Spotify CDN fallback (no proprietary H.264/AAC codecs)
SPOTIFY_CEF_VERSION="${SPOTIFY_CEF_VERSION:-158.0.7+g8900448+chromium-158.0.8127.108}"
SPOTIFY_URL="https://cef-builds.spotifycdn.com/cef_binary_${SPOTIFY_CEF_VERSION//+/%2B}_macosarm64_minimal.tar.bz2"

# uBlock Origin Lite (MV3) Chromium build
UBOL_VERSION="${UBOL_VERSION:-2026.1204.2038}"
UBOL_URL="${UBOL_URL:-https://github.com/uBlockOrigin/uBOL-home/releases/download/${UBOL_VERSION}/uBOLite_${UBOL_VERSION}.chromium.zip}"

mkdir -p "${CEF_DIR}" "${EXT_DIR}"

fetch_cef() {
    local stamp_file="${CEF_DIR}/.vellum-cef-version"
    local wrapper_lib="${CEF_DIR}/build/libcef_dll_wrapper/libcef_dll_wrapper.a"
    local framework_dir="${CEF_DIR}/Release/Chromium Embedded Framework.framework"

    if [[ -f "${stamp_file}" && "$(cat "${stamp_file}")" == "${CEF_VERSION}" && -f "${wrapper_lib}" && -d "${framework_dir}" ]]; then
        echo "CEF ${CEF_VERSION} (arm64) already prepared in Vendor/CEF."
        return 0
    fi

    local extracted_marker="${CEF_DIR}/.vellum-cef-extracted"
    if [[ ! -d "${framework_dir}" || ! -f "${CEF_DIR}/CMakeLists.txt" ]]; then
        if [[ -n "${CEF_LOCAL_DIR:-}" ]]; then
            echo "Using local CEF distribution from ${CEF_LOCAL_DIR}..."
            rm -rf "${CEF_DIR}"
            mkdir -p "${CEF_DIR}"
            rsync -a "${CEF_LOCAL_DIR%/}/" "${CEF_DIR}/"
        else
            local url="${CEF_ARCHIVE_URL:-}"
            local expected_sha=""
            if [[ -n "${url}" ]]; then
                echo "Downloading custom CEF archive from ${url}..."
            elif [[ "${CEF_USE_OFFICIAL_SPOTIFY:-0}" == "1" ]]; then
                url="${SPOTIFY_URL}"
                CEF_VERSION="${SPOTIFY_CEF_VERSION}"
                echo "Downloading official Spotify CEF ${CEF_VERSION} (without proprietary codecs)..."
            else
                url="${CEF_DEFAULT_URL}"
                expected_sha="${CEF_DEFAULT_SHA256}"
                echo "Downloading CEF ${CEF_VERSION} (arm64, H.264/AAC + Widevine)..."
            fi

            local tmp_archive
            tmp_archive="$(mktemp -t vellum-cef.XXXXXX.tar.bz2)"
            trap 'rm -f "${tmp_archive}"' RETURN

            curl -fL --retry 3 --progress-bar "${url}" -o "${tmp_archive}"

            if [[ -n "${expected_sha}" ]]; then
                local actual_sha
                actual_sha="$(shasum -a 256 "${tmp_archive}" | awk '{print $1}')"
                if [[ "${actual_sha}" != "${expected_sha}" ]]; then
                    echo "error: CEF SHA256 mismatch! expected=${expected_sha}, actual=${actual_sha}" >&2
                    exit 1
                fi
                echo "SHA256 verified: ${actual_sha}"
            fi

            echo "Extracting CEF archive..."
            rm -rf "${CEF_DIR}"
            mkdir -p "${CEF_DIR}"
            tar -xjf "${tmp_archive}" --strip-components=1 -C "${CEF_DIR}"
        fi
        printf "%s\n" "${CEF_VERSION}" > "${extracted_marker}"
    else
        echo "CEF archive already extracted in ${CEF_DIR}, reusing."
    fi

    echo "Building libcef_dll_wrapper.a (arm64, Release)..."
    local generator_args=()
    if command -v ninja >/dev/null 2>&1; then
        generator_args=(-G Ninja)
    fi

    local dev_dir sdk_path cc_path cxx_path
    dev_dir="$(xcode-select -p)"
    if [[ -d "${dev_dir}/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk" ]]; then
        sdk_path="${dev_dir}/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk"
    else
        sdk_path="$(xcrun --sdk macosx --show-sdk-path)"
    fi
    cc_path="$(xcrun --find clang)"
    cxx_path="$(xcrun --find clang++)"

    rm -rf "${CEF_DIR}/build"
    cmake -S "${CEF_DIR}" -B "${CEF_DIR}/build" \
        "${generator_args[@]}" \
        -DPROJECT_ARCH=arm64 \
        -DCMAKE_BUILD_TYPE=Release \
        -DCMAKE_OSX_ARCHITECTURES=arm64 \
        -DCMAKE_OSX_DEPLOYMENT_TARGET=15.0 \
        -DCMAKE_OSX_SYSROOT="${sdk_path}" \
        -DCMAKE_C_COMPILER="${cc_path}" \
        -DCMAKE_CXX_COMPILER="${cxx_path}" \
        -DUSE_SANDBOX=OFF

    cmake --build "${CEF_DIR}/build" --target libcef_dll_wrapper --parallel

    # Normalize wrapper library output path across Ninja / Unix Makefiles / Xcode generators
    if [[ ! -f "${wrapper_lib}" ]]; then
        local found_lib
        found_lib="$(find "${CEF_DIR}/build" -name 'libcef_dll_wrapper.a' | head -n 1)"
        if [[ -z "${found_lib}" ]]; then
            echo "error: libcef_dll_wrapper.a was not produced." >&2
            exit 1
        fi
        mkdir -p "$(dirname "${wrapper_lib}")"
        cp -f "${found_lib}" "${wrapper_lib}"
    fi

    printf "%s\n" "${CEF_VERSION}" > "${stamp_file}"
    echo "CEF ${CEF_VERSION} ready at ${CEF_DIR}"
}

fetch_ubol() {
    local stamp_file="${UBOL_DIR}/.vellum-ubol-version"
    if [[ -f "${stamp_file}" && "$(cat "${stamp_file}")" == "${UBOL_VERSION}" && -f "${UBOL_DIR}/manifest.json" ]]; then
        echo "uBlock Origin Lite ${UBOL_VERSION} already prepared in Vendor/Extensions/ubol."
        return 0
    fi

    echo "Downloading uBlock Origin Lite ${UBOL_VERSION} (Chromium MV3)..."
    local tmp_zip
    tmp_zip="$(mktemp -t vellum-ubol.XXXXXX.zip)"
    trap 'rm -f "${tmp_zip}"' RETURN

    curl -fL --retry 3 --progress-bar "${UBOL_URL}" -o "${tmp_zip}"

    rm -rf "${UBOL_DIR}"
    mkdir -p "${UBOL_DIR}"
    unzip -qo "${tmp_zip}" -d "${UBOL_DIR}"

    if [[ ! -f "${UBOL_DIR}/manifest.json" ]]; then
        echo "error: uBOL manifest.json missing after extraction." >&2
        exit 1
    fi

    printf "%s\n" "${UBOL_VERSION}" > "${stamp_file}"
    echo "uBlock Origin Lite ${UBOL_VERSION} ready at ${UBOL_DIR}"
}

fetch_cef
fetch_ubol
