#!/usr/bin/env bash
# Builds a release binary and wraps it in a .app bundle.
#
# The bundle exists mainly for LSUIElement: a bare SPM binary works, but macOS
# treats an unbundled executable inconsistently around window levels and
# activation. A real bundle makes the accessory behaviour reliable.
set -euo pipefail

cd "$(dirname "$0")/.."

APP_NAME="Notch Usage"
BUNDLE_ID="dev.notchusage.app"
VERSION="${VERSION:-0.1.0}"
DIST="dist"
APP="${DIST}/${APP_NAME}.app"

echo "==> Building release binary"
swift build -c release --product NotchUsage

echo "==> Assembling ${APP}"
rm -rf "${APP}"
mkdir -p "${APP}/Contents/MacOS" "${APP}/Contents/Resources"
cp "$(swift build -c release --product NotchUsage --show-bin-path)/NotchUsage" \
   "${APP}/Contents/MacOS/${APP_NAME}"

cat > "${APP}/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key>              <string>${APP_NAME}</string>
    <key>CFBundleDisplayName</key>       <string>${APP_NAME}</string>
    <key>CFBundleIdentifier</key>        <string>${BUNDLE_ID}</string>
    <key>CFBundleExecutable</key>        <string>${APP_NAME}</string>
    <key>CFBundlePackageType</key>       <string>APPL</string>
    <key>CFBundleShortVersionString</key><string>${VERSION}</string>
    <key>CFBundleVersion</key>           <string>${VERSION}</string>
    <key>LSMinimumSystemVersion</key>    <string>14.0</string>
    <!-- Accessory app: no Dock icon, no menu bar presence. -->
    <key>LSUIElement</key>               <true/>
    <key>NSHighResolutionCapable</key>   <true/>
</dict>
</plist>
PLIST

# Sign with a real identity if one is available.
#
# This is not cosmetic. Keychain ACLs bind to a *code identity*, and an ad-hoc
# signature has none — macOS falls back to the binary's CDHash, which changes on
# every build. The practical effect is that "Always Allow" is forgotten every
# time you rebuild, because as far as the Keychain is concerned each build is a
# different app. Signing with a certificate gives a stable identity, so the
# grant sticks.
#
# Override with: SIGN_IDENTITY="Developer ID Application: ..." ./scripts/bundle.sh
if [ -z "${SIGN_IDENTITY:-}" ]; then
  IDENTITIES=$(security find-identity -v -p codesigning 2>/dev/null || true)
  # `|| true` on every grep: under `set -e`, a grep that matches nothing exits
  # non-zero and would abort the whole script — which is exactly what happens
  # on a machine with no Developer ID certificate.
  # Prefer Developer ID (distributable); fall back to Apple Development (local).
  SIGN_IDENTITY=$(printf '%s\n' "${IDENTITIES}" \
    | grep -o '"Developer ID Application: [^"]*"' | head -1 | tr -d '"' || true)
  if [ -z "${SIGN_IDENTITY}" ]; then
    SIGN_IDENTITY=$(printf '%s\n' "${IDENTITIES}" \
      | grep -o '"Apple Development: [^"]*"' | head -1 | tr -d '"' || true)
  fi
fi

if [ -n "${SIGN_IDENTITY}" ]; then
  echo "==> Signing as: ${SIGN_IDENTITY}"
  codesign --force --options runtime --timestamp=none \
           --sign "${SIGN_IDENTITY}" "${APP}"
  codesign -dv "${APP}" 2>&1 | grep -E "Authority|TeamIdentifier" | head -2 || true
else
  echo "==> No signing identity found; leaving ad-hoc signed."
  echo "    macOS will re-prompt for Keychain access after every rebuild."
fi

echo "==> Built ${APP}"
echo "    Run with: open '${APP}'"
echo
echo "For public distribution you additionally need notarisation:"
echo "  xcrun notarytool submit ... && xcrun stapler staple '${APP}'"
