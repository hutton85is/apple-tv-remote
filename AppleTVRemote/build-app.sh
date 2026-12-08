#!/bin/bash
# Builds "Apple TV Remote", installs it in /Applications, and installs its
# helper (Python + pyatv). Run from Terminal:  bash build-app.sh
set -euo pipefail
cd "$(dirname "$0")"

APP_NAME="Apple TV Remote"
BUNDLE_ID="local.appletvremote.mac"
SUPPORT="$HOME/Library/Application Support/AppleTVRemote"
INSTALLED="/Applications/$APP_NAME.app"
# A certificate kept in your login keychain, so every build has the same
# signature and macOS remembers the Accessibility permission.
SIGN_IDENTITY="AppleTVRemote Local Signing"

echo "==> Checking tools"
if ! xcode-select -p >/dev/null 2>&1; then
    echo "Xcode Command Line Tools are missing. Installing them now..."
    xcode-select --install || true
    echo "Run this script again when the installer has finished."
    exit 1
fi
if ! command -v python3 >/dev/null 2>&1; then
    echo "python3 not found. Install the Xcode Command Line Tools (xcode-select --install)."
    exit 1
fi

echo "==> Installing the Apple TV helper (pyatv) in $SUPPORT"
mkdir -p "$SUPPORT"
if [ ! -x "$SUPPORT/venv/bin/python3" ]; then
    python3 -m venv "$SUPPORT/venv"
fi
"$SUPPORT/venv/bin/python3" -m pip install --quiet --upgrade pip
# srptools 2.x changed its API and breaks pyatv pairing, so keep it below 2.
"$SUPPORT/venv/bin/python3" -m pip install --quiet --upgrade "pyatv>=0.14" "srptools<2"

echo "==> Building the app"
swift build -c release
BIN_DIR="$(swift build -c release --show-bin-path)"

STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
APP="$STAGE/$APP_NAME.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/AppleTVRemote" "$APP/Contents/MacOS/AppleTVRemote"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Helper/atv_bridge.py "$APP/Contents/Resources/atv_bridge.py"

echo "==> Signing"
if ! security find-identity -p codesigning | grep -q "$SIGN_IDENTITY"; then
    echo "Creating the signing certificate \"$SIGN_IDENTITY\" (one time only)"
    CERT_DIR="$(mktemp -d)"
    cat > "$CERT_DIR/cert.cnf" <<EOF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $SIGN_IDENTITY
[ext]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
EOF
    /usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 \
        -config "$CERT_DIR/cert.cnf" \
        -keyout "$CERT_DIR/key.pem" -out "$CERT_DIR/cert.pem" >/dev/null 2>&1
    /usr/bin/openssl pkcs12 -export -inkey "$CERT_DIR/key.pem" -in "$CERT_DIR/cert.pem" \
        -name "$SIGN_IDENTITY" -out "$CERT_DIR/id.p12" -passout pass:appletvremote
    security import "$CERT_DIR/id.p12" -k "$HOME/Library/Keychains/login.keychain-db" \
        -P appletvremote -T /usr/bin/codesign >/dev/null
    rm -rf "$CERT_DIR"
fi

if codesign --force --sign "$SIGN_IDENTITY" "$APP" 2>/dev/null; then
    SIGNED_WITH="$(security find-certificate -c "$SIGN_IDENTITY" -Z | awk '/SHA-1/ {print $3; exit}')"
else
    echo "Couldn't sign with \"$SIGN_IDENTITY\"; using a temporary signature instead."
    echo "(macOS will then ask for the Accessibility permission again after each build.)"
    codesign --force --sign - "$APP"
    SIGNED_WITH="adhoc-$(date +%s)"
fi

# When the signature changes (first build with the certificate, or a
# temporary signature), the old Accessibility entry no longer matches.
# Clear it so macOS asks once, cleanly.
MARKER="$SUPPORT/signed-with"
if [ "$(cat "$MARKER" 2>/dev/null || true)" != "$SIGNED_WITH" ]; then
    tccutil reset Accessibility "$BUNDLE_ID" >/dev/null 2>&1 || true
    echo "$SIGNED_WITH" > "$MARKER"
    PERMISSION_RESET=1
else
    PERMISSION_RESET=0
fi

echo "==> Installing in /Applications"
osascript -e "quit app \"$APP_NAME\"" >/dev/null 2>&1 || true
pkill -x AppleTVRemote >/dev/null 2>&1 || true
sleep 1
rm -rf "$INSTALLED"
ditto "$APP" "$INSTALLED"
# Remove the copy older versions of this script left behind.
rm -rf "build/$APP_NAME.app"

echo
echo "Installed: $INSTALLED"
if [ "$PERMISSION_RESET" = "1" ]; then
    echo "macOS will ask once for the Accessibility permission. Allow it, and it"
    echo "will be remembered for future builds."
fi
open "$INSTALLED"
