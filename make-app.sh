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
cp .build/release/gliff-mac "$app/Contents/MacOS/gliff-mac-bin"

# A launcher so the app can carry default arguments.
host=${1:-}
cat > "$app/Contents/MacOS/gliff-mac" <<EOF
#!/bin/sh
exec "\$(dirname "\$0")/gliff-mac-bin" ${host:+--default-host "$host"} "\$@"
EOF
chmod +x "$app/Contents/MacOS/gliff-mac"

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
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>NSHumanReadableCopyright</key><string>© 2026 peter-singh</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
EOF
codesign --force --sign - "$app/Contents/MacOS/gliff-mac-bin" >/dev/null 2>&1 || true
codesign --force --sign - "$app" >/dev/null 2>&1 || true
echo "built $app"
