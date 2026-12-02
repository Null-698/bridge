#!/usr/bin/env bash
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
output=${1:-"$root/Bridge-Android.apk"}
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

download() {
    local file=$1 hash=$2
    curl --fail --silent --show-error --location --retry 2 \
        "https://dl.google.com/android/repository/$file" -o "$work/$file"
    printf '%s  %s\n' "$hash" "$work/$file" | sha256sum --check --status
    unzip -q "$work/$file" -d "$work/sdk"
}

mkdir -p "$work/sdk" "$work/classes" "$work/dex" "$work/generated"
download platform-35_r02.zip 0988cacad01b38a18a47bac14a0695f246bc76c1b06c0eeb8eb0dc825ab0c8e0
download build-tools_r35_linux.zip bd3a4966912eb8b30ed0d00b0cda6b6543b949d5ffe00bea54c04c81e1561d88
zxing="$work/zxing.jar"
curl --fail --silent --show-error --location --retry 2 \
    https://repo.maven.apache.org/maven2/com/google/zxing/core/3.5.4/core-3.5.4.jar -o "$zxing"
printf '%s  %s\n' 71de5d89341b5fcf5dd89da7f44e84d825d0e084cdf3ec77c9abe26b0f0ceb13 "$zxing" | sha256sum --check --status
platform=$(find "$work/sdk" -name android.jar -print -quit)
tools=$(dirname "$(find "$work/sdk" -name aapt2 -print -quit)")
app="$root/android/app/src/main"

sed 's/<manifest xmlns:/<manifest package="app.localbridge.relay" xmlns:/' \
    "$app/AndroidManifest.xml" > "$work/AndroidManifest.xml"
"$tools/aapt2" compile --dir "$app/res" -o "$work/resources.zip"
"$tools/aapt2" link -I "$platform" --manifest "$work/AndroidManifest.xml" \
    --min-sdk-version 33 --target-sdk-version 35 --version-code 12 --version-name 0.8.0 \
    --java "$work/generated" -o "$work/unsigned.apk" "$work/resources.zip"

mapfile -d '' sources < <(find "$app/java" "$work/generated" -name '*.java' -print0)
javac --release 17 -encoding UTF-8 -cp "$platform:$zxing" -d "$work/classes" "${sources[@]}"
mapfile -d '' classes < <(find "$work/classes" -name '*.class' -print0)
"$tools/d8" --min-api 33 --lib "$platform" --output "$work/dex" "${classes[@]}" "$zxing"
zip -q -j "$work/unsigned.apk" "$work/dex/classes.dex"
bash "$root/scripts/build-opus.sh" android "$work/opus"
mkdir -p "$work/opus/assets"
cp "$root/native/licenses/OPUS-LICENSE.txt" "$work/opus/assets/"
(
    cd "$work/opus"
    zip -0qr "$work/unsigned.apk" lib assets
)
"$tools/zipalign" -f -P 16 4 "$work/unsigned.apk" "$work/aligned.apk"

keytool -genkeypair -keystore "$work/debug.keystore" -storepass android -keypass android \
    -alias androiddebugkey -keyalg RSA -keysize 2048 -validity 10000 \
    -dname 'CN=Android Debug,O=Android,C=US'
"$tools/apksigner" sign --ks "$work/debug.keystore" --ks-pass pass:android \
    --key-pass pass:android --out "$output" "$work/aligned.apk"
"$tools/apksigner" verify --verbose "$output"
