#!/usr/bin/env bash
set -euo pipefail
[[ $VERSION =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
tag="v$VERSION"
# Never replace an existing version or attach new APKs to a stale tag.
tags=$(gh api "repos/$GITHUB_REPOSITORY/git/matching-refs/tags/$tag" --jq '.[].ref')
if grep -Fxq "refs/tags/$tag" <<< "$tags"; then
  echo "::notice::$tag already exists; keeping the existing release."
  exit 0
fi
# An older run can finish after a newer push. Only publish the branch head.
head=$(gh api "repos/$GITHUB_REPOSITORY/commits/$GITHUB_REF_NAME" --jq .sha)
if [[ $head != "$GITHUB_SHA" ]]; then
  echo '::notice::Branch has moved; skipping release of an older commit.'
  exit 0
fi
(cd dist && sha256sum -c SHA256SUMS.txt)
assets=(dist/SHA256SUMS.txt dist/yamabiko-android-update.json)
for abi in arm64-v8a armeabi-v7a x86_64; do
  assets+=("dist/yamabiko-android-$abi-$VERSION.apk")
done
gh release create "$tag" "${assets[@]}" --target "$GITHUB_SHA" --latest \
  --title "Marmot Android $tag" --notes-file "docs/releases/$VERSION.md"
