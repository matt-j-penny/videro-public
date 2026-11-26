#!/bin/bash
set -euo pipefail

# Usage: scripts/release.sh
# Bundles a release build, signs it for Sparkle and publishes it with appcast.xml to R2.
# Bump CFBundleVersion in Info.plist first; Sparkle compares it to decide what is newer.
# Needs .env.release with R2_ACCOUNT_ID, R2_ACCESS_KEY_ID, R2_SECRET_ACCESS_KEY, R2_BUCKET, R2_PUBLIC_BASE_URL
# and the Sparkle signing key in the login Keychain (account "videro").

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
set -a
# shellcheck disable=SC1091
. "$ROOT/.env.release"
set +a

PLIST="$ROOT/Sources/Videro/Resources/Info.plist"
VERSION="$(plutil -extract CFBundleShortVersionString raw "$PLIST")"
BUILD="$(plutil -extract CFBundleVersion raw "$PLIST")"
MINIMUM_SYSTEM="$(plutil -extract LSMinimumSystemVersion raw "$PLIST")"
FEED_URL="$(plutil -extract SUFeedURL raw "$PLIST")"
PREFIX="videro"
PUBLIC_URL="$R2_PUBLIC_BASE_URL/$PREFIX"
UPLOAD_URL="https://$R2_ACCOUNT_ID.r2.cloudflarestorage.com/$R2_BUCKET/$PREFIX"
ARCHIVE_NAME="Videro-$VERSION-$BUILD.zip"
ARCHIVE="$ROOT/.build/$ARCHIVE_NAME"
SOURCE_NAME="Videro-$VERSION-$BUILD-source.zip"
SOURCE_ARCHIVE="$ROOT/.build/$SOURCE_NAME"
APPCAST="$ROOT/.build/appcast.xml"

# GPLv3: the published source must be exactly what the app was built from.
if [ -n "$(git -C "$ROOT" status --porcelain)" ]; then
  echo "!! commit or stash every change first; the source archive is built from HEAD" >&2
  exit 1
fi

if [ "$FEED_URL" != "$PUBLIC_URL/appcast.xml" ]; then
  echo "!! SUFeedURL is $FEED_URL but releases publish to $PUBLIC_URL/appcast.xml" >&2
  exit 1
fi

PUBLISHED_BUILD="$(curl -sf "$PUBLIC_URL/appcast.xml" | sed -n 's:.*<sparkle\:version>\([0-9]*\)</sparkle\:version>.*:\1:p' | head -1 || true)"
if [ -n "$PUBLISHED_BUILD" ] && [ "$BUILD" -le "$PUBLISHED_BUILD" ]; then
  echo "!! build $BUILD is not newer than published build $PUBLISHED_BUILD; bump CFBundleVersion" >&2
  exit 1
fi

"$ROOT/scripts/bundle.sh" release

echo "==> Archiving $ARCHIVE_NAME"
rm -f "$ARCHIVE"
ditto -c -k --sequesterRsrc --keepParent "$ROOT/.build/Videro.app" "$ARCHIVE"

echo "==> Archiving $SOURCE_NAME"
rm -f "$SOURCE_ARCHIVE"
git -C "$ROOT" archive --format=zip --prefix="Videro-$VERSION/" -o "$SOURCE_ARCHIVE" HEAD

echo "==> Signing archive for Sparkle"
SIGNATURE="$("$ROOT/.build/artifacts/sparkle/Sparkle/bin/sign_update" --account videro "$ARCHIVE")"

cat > "$APPCAST" <<EOF
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>Videro</title>
    <item>
      <title>Videro $VERSION</title>
      <pubDate>$(LC_ALL=C date -u "+%a, %d %b %Y %H:%M:%S +0000")</pubDate>
      <sparkle:version>$BUILD</sparkle:version>
      <sparkle:shortVersionString>$VERSION</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>$MINIMUM_SYSTEM</sparkle:minimumSystemVersion>
      <enclosure url="$PUBLIC_URL/$ARCHIVE_NAME" type="application/octet-stream" $SIGNATURE />
    </item>
  </channel>
</rss>
EOF

upload() {
  curl -sSf --aws-sigv4 "aws:amz:auto:s3" \
    --user "$R2_ACCESS_KEY_ID:$R2_SECRET_ACCESS_KEY" \
    -H "Content-Type: $2" -H "Cache-Control: $3" \
    -T "$1" "$UPLOAD_URL/$(basename "$1")"
}

publish_latest() {
  curl -sSf -X PUT --aws-sigv4 "aws:amz:auto:s3" \
    --user "$R2_ACCESS_KEY_ID:$R2_SECRET_ACCESS_KEY" \
    -H "x-amz-copy-source: /$R2_BUCKET/$PREFIX/$1" \
    -H "x-amz-metadata-directive: REPLACE" \
    -H "Content-Type: application/zip" -H "Cache-Control: no-cache" \
    "$UPLOAD_URL/$2" >/dev/null
}

# The archives go up first so the appcast never points at a missing file.
echo "==> Uploading $SOURCE_NAME"
upload "$SOURCE_ARCHIVE" "application/zip" "public, max-age=31536000, immutable"
echo "==> Uploading $ARCHIVE_NAME"
upload "$ARCHIVE" "application/zip" "public, max-age=31536000, immutable"
echo "==> Uploading appcast.xml"
upload "$APPCAST" "application/xml" "no-cache"

# Stable links to the newest app and its source.
publish_latest "$ARCHIVE_NAME" "Videro.zip"
publish_latest "$SOURCE_NAME" "Videro-source.zip"

echo "==> Published Videro $VERSION ($BUILD): $PUBLIC_URL/appcast.xml"
echo "   Source: $PUBLIC_URL/Videro-source.zip"
