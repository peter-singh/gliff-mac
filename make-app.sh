#!/bin/sh
# Build a release gliff-mac.app in ./build. Pass a host to make it the
# default, e.g. ./make-app.sh omarchy; Settings can still change it. Without
# one, the app asks on first launch.
set -eu
cd "$(dirname "$0")"
swift build -c release
app=build/gliff-mac.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS"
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
  <key>CFBundleShortVersionString</key><string>0.1.0</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
EOF
codesign --force --sign - "$app/Contents/MacOS/gliff-mac-bin" >/dev/null 2>&1 || true
codesign --force --sign - "$app" >/dev/null 2>&1 || true
echo "built $app"
