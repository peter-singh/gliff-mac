#!/bin/sh
# Build a release gliff-mac.app in ./build. Pass a host to make it the
# default, e.g. ./make-app.sh omarchy; Settings can still change it. Without
# one, the app asks on first launch.
set -eu
cd "$(dirname "$0")"
swift build -c release
app=build/gliff-mac.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
swift scripts/make-icon.swift "$app/Contents/Resources/AppIcon.icns"

# The version is set in the code; the build number counts commits.
version=$(sed -n 's/.*static let version = "\(.*\)".*/\1/p' Sources/GliffKit/AppInfo.swift)
build=$(git rev-list --count HEAD 2>/dev/null || echo 0)
commit=$(git rev-parse --short HEAD 2>/dev/null || true)
if [ -n "$commit" ] && [ -n "$(git status --porcelain -- Sources Package.swift 2>/dev/null)" ]; then
  commit="$commit, modified"
fi
cp .build/release/gliff-mac "$app/Contents/MacOS/gliff-mac"

# A default host is kept in Info.plist, so the app's executable is the
# program itself: macOS gives permissions such as Accessibility to it.
host=${1:-}

cat > "$app/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>gliff-mac</string>
  <key>CFBundleDisplayName</key><string>gliff${host:+ · $host}</string>
  <key>CFBundleIdentifier</key><string>local.gliff-mac</string>
  <key>CFBundleExecutable</key><string>gliff-mac</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$version</string>
  <key>CFBundleVersion</key><string>$build</string>
  <key>GliffCommit</key><string>$commit</string>
  <key>GliffDefaultHost</key><string>$host</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>NSHumanReadableCopyright</key><string>© 2026 peter-singh</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
EOF
# Sign with a development certificate when there is one, so that the
# Accessibility permission (for sending system shortcuts) outlasts a rebuild:
# macOS ties it to the signature, and an ad-hoc one changes with every build.
# GLIFF_SIGN_IDENTITY names another certificate, or "-" for ad-hoc.
identity=${GLIFF_SIGN_IDENTITY:-}
if [ -z "$identity" ]; then
  identity=$(security find-identity -v -p codesigning 2>/dev/null \
    | sed -n 's/.*\([0-9A-F]\{40\}\) "Apple Development.*/\1/p' | head -1)
fi
[ -n "$identity" ] || identity=-
if ! codesign --force --sign "$identity" "$app" >/dev/null 2>&1; then
  identity=-
  codesign --force --sign - "$app" >/dev/null 2>&1 || true
fi
if [ "$identity" = - ]; then signed="ad-hoc"; else signed="with $identity"; fi
echo "built $app (signed $signed)"
