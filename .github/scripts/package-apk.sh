#!/usr/bin/env bash
# Run on a fresh runner, not in Gradle or the Flutter build environment.
set -euo pipefail
abis=(arm64-v8a armeabi-v7a x86_64)
version=$(sed -nE 's/^version: ([0-9]+\.[0-9]+\.[0-9]+)\+[0-9]+$/\1/p' mobile/trial/pubspec.yaml)
[[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo '::error::Invalid app version'; exit 1; }
grep -Fxq "const String kAppVersion = '$version';" mobile/trial/lib/theme.dart || {
  echo '::error::Keep kAppVersion in sync with pubspec.yaml'; exit 1;
}
echo "version=$version" >> "$GITHUB_OUTPUT"
mkdir dist
if [[ -z ${KEYSTORE_BASE64:-}${STORE_PASSWORD:-}${KEY_ALIAS:-}${KEY_PASSWORD:-} ]]; then
  echo '::warning::No release key available. Test artifacts only; skipping GitHub Release.'
  for abi in "${abis[@]}"; do cp "input/app-$abi-release.apk" dist/; done
  echo 'signed=false' >> "$GITHUB_OUTPUT"
  exit 0
fi
: "${KEYSTORE_BASE64:?Missing ANDROID_KEYSTORE_BASE64}" "${STORE_PASSWORD:?Missing ANDROID_KEYSTORE_PASSWORD}"
: "${KEY_ALIAS:?Missing ANDROID_KEY_ALIAS}" "${KEY_PASSWORD:?Missing ANDROID_KEY_PASSWORD}"
notes="docs/releases/$version.md"
grep -Fxq '## 简体中文' "$notes" && grep -Fxq '## English' "$notes" || {
  echo "::error::Missing bilingual release notes: $notes"; exit 1;
}
tools=$(find -L "$ANDROID_HOME/build-tools" -mindepth 1 -maxdepth 1 -type d -name '[0-9]*' | sort -V | tail -1)
[[ -x $tools/apksigner && -x $tools/zipalign ]]
ks=$(mktemp "$RUNNER_TEMP/marmot.XXXXXXXX")
trap 'rm -f "$ks"' EXIT
printf '%s' "$KEYSTORE_BASE64" | base64 --decode > "$ks"
unset KEYSTORE_BASE64
cert=$(keytool -exportcert -keystore "$ks" -storepass:env STORE_PASSWORD -alias "$KEY_ALIAS" | sha256sum | cut -d' ' -f1)
for abi in "${abis[@]}"; do
  apk="dist/yamabiko-android-$abi-$version.apk"
  "$tools/apksigner" sign --ks "$ks" --ks-key-alias "$KEY_ALIAS" \
    --ks-pass env:STORE_PASSWORD --key-pass env:KEY_PASSWORD \
    --debuggable-apk-permitted false --v4-signing-enabled false \
    --out "$apk" "input/app-$abi-release.apk"
  "$tools/zipalign" -c 4 "$apk"
  # Build Tools 37 prints "V3.0 Signer:" instead of "Signer #1". Compare
  # every distinct certificate digest; never accept an empty or mixed set.
  actual=$("$tools/apksigner" verify --print-certs "$apk" |
    awk '/ certificate SHA-256 digest: / {print tolower($NF)}' | sort -u)
  [[ $actual == "$cert" ]] || {
    echo "::error::Unexpected signing certificate for $abi (expected $cert, found ${actual:-none})"; exit 1;
  }
done
rm -f "$ks"
unset STORE_PASSWORD KEY_PASSWORD KEY_ALIAS
printf 'Certificate SHA-256: `%s`\n' "$cert" >> "$GITHUB_STEP_SUMMARY"
python3 mobile/trial/tool/update_manifest.py --version "$version" --dir dist \
  --base "$GITHUB_SERVER_URL/$GITHUB_REPOSITORY/releases/download/v$version" --notes "$(cat "$notes")"
(cd dist && sha256sum ./*.apk yamabiko-android-update.json > SHA256SUMS.txt)
echo 'signed=true' >> "$GITHUB_OUTPUT"
