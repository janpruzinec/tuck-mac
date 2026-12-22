#!/bin/bash
# Builds Tuck.app (Apple silicon + Intel, ad-hoc signed) and Tuck.zip into build/.
#   ./build.sh            full build + zip
#   ARCHS=arm64 ./build.sh   quicker local build
set -e
cd "$(dirname "$0")"
OUT=build; APP="$OUT/Tuck.app"
ARCHS="${ARCHS:-arm64 x86_64}"; OPT="${OPT:--O}"
rm -rf "$OUT" && mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
for arch in $ARCHS; do
  swiftc $OPT -swift-version 5 -target $arch-apple-macos13.0 Sources/*.swift -o "$OUT/Tuck-$arch"
done
lipo -create $(for a in $ARCHS; do echo "$OUT/Tuck-$a"; done) -output "$APP/Contents/MacOS/Tuck"
for a in $ARCHS; do rm "$OUT/Tuck-$a"; done
cp Info.plist "$APP/Contents/Info.plist"
xattr -cr "$APP"
# SIGN_ID: a stable local identity keeps Keychain "Always Allow" across updates; falls back to ad-hoc (shareable).
SIGN_ID="${SIGN_ID:--}"
if [ "$SIGN_ID" != "-" ] && ! security find-identity -p codesigning 2>/dev/null | grep -q "$SIGN_ID"; then SIGN_ID="-"; fi
# Sign a clean copy outside Documents (iCloud can tag files in place, which codesign rejects as "detritus").
SIGN_TMP="$(mktemp -d)"; ditto --norsrc --noextattr --noacl "$APP" "$SIGN_TMP/app.app"
codesign --force --deep --sign "$SIGN_ID" "$SIGN_TMP/app.app"
rm -rf "$APP"; ditto --norsrc --noextattr --noacl "$SIGN_TMP/app.app" "$APP"; rm -rf "$SIGN_TMP"
codesign --verify --deep --strict "$APP"
( cd "$OUT" && ditto -c -k --keepParent Tuck.app Tuck.zip )
echo "Built $APP and $OUT/Tuck.zip"
