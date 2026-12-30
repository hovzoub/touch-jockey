#!/bin/bash
# Called by build.sh. Cache verified, unmodified upstream releases outside the source tree.
set -euo pipefail
app="$1"
helpers="$app/Contents/Helpers"
cache=build/tools
mkdir -p "$cache" "$helpers"
fetch() {
    local url="$1" path="$cache/$2" digest="$3"
    if [[ ! -f "$path" || "$(shasum -a 256 "$path" | cut -d' ' -f1)" != "$digest" ]]; then
        curl --proto '=https' --proto-redir '=https' --fail --location --silent --show-error \
            --connect-timeout 15 --max-time 240 --retry 2 "$url" -o "$path.part"
        echo "$digest  $path.part" | shasum -a 256 -c -
        mv "$path.part" "$path"
    fi
}
fetch https://github.com/yt-dlp/yt-dlp/releases/download/2026.12.12/yt-dlp_macos yt-dlp \
    1f5896e8d8f6a29c97ce1b9831923284cbe852d086a52b9d7286065e5bbed619
install -m 755 "$cache/yt-dlp" "$helpers/yt-dlp"
for arch in $(lipo -archs "$app/Contents/MacOS/TouchJockey"); do
    case "$arch" in
        arm64) cpu=aarch64; sha=ca251cc3a3e5372d6e3e45fe897f618b85b810996d23397d5c07c2581e7d0b85 ;;
        x86_64) cpu=x86_64; sha=23cf3f22b41bed39eb3b417f75420125241a6813f82d2e13c582b3d7da54f26c ;;
        *) exit 1 ;;
    esac
    fetch "https://github.com/denoland/deno/releases/download/v2.9.10/deno-$cpu-apple-darwin.zip" "deno-$arch.zip" "$sha"
    unzip -p "$cache/deno-$arch.zip" deno > "$helpers/deno-$arch"
    chmod 755 "$helpers/deno-$arch"
    codesign --verify "$helpers/deno-$arch"
done
codesign --verify "$helpers/yt-dlp"
cp -R scripts/song-tools "$app/Contents/Resources/"
