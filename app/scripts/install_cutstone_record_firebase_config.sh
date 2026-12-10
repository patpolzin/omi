#!/usr/bin/env bash
set -euo pipefail

# Install cutstone record's Firebase client config for an iOS prod build.
#
# Runs the shared installer first (it places every file the build reads), then puts
# cutstone record's own iOS files from setup/cutstone-record-firebase/ over the prod ones:
#   GoogleService-Info.plist -> ios/Config/Prod/GoogleService-Info.plist
#   firebase_options_prod.dart -> lib/firebase_options_prod.dart
# Xcode's prod configurations copy ios/Config/Prod/GoogleService-Info.plist into Runner/.
# Omi's own workflows keep using setup/release-firebase/ unchanged.
#
# The files are client config (project id, app id, the iOS API key), the same values every
# shipped IPA carries. The backend's service-account key is a secret and never goes here.
#
# Usage: scripts/install_cutstone_record_firebase_config.sh [app-dir]

APP_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SRC_DIR="$APP_DIR/setup/cutstone-record-firebase"
DEST_DIR="${1:-$APP_DIR}"
PROJECT_ID="cutstone-record"
BUNDLE_ID="com.patrickpolzin.cutstone.record"

bash "$APP_DIR/scripts/install_release_firebase_config.sh" "$DEST_DIR"

install_file() {
  local source="$SRC_DIR/$1"
  local target="$DEST_DIR/$2"
  [[ -f "$source" ]] || { echo "missing cutstone record Firebase config: $source" >&2; exit 1; }
  mkdir -p "$(dirname "$target")"
  cp "$source" "$target"
}

require() {
  local file="$DEST_DIR/$1"
  local text="$2"
  grep -qF -- "$text" "$file" || {
    echo "$1 does not contain $text" >&2
    exit 1
  }
}

install_file GoogleService-Info.plist ios/Config/Prod/GoogleService-Info.plist
install_file firebase_options_prod.dart lib/firebase_options_prod.dart

require ios/Config/Prod/GoogleService-Info.plist "<string>$PROJECT_ID</string>"
require ios/Config/Prod/GoogleService-Info.plist "<string>$BUNDLE_ID</string>"
require lib/firebase_options_prod.dart "projectId: '$PROJECT_ID',"
require lib/firebase_options_prod.dart "iosBundleId: '$BUNDLE_ID',"

echo "Installed cutstone record Firebase client config (iOS prod: $PROJECT_ID)."
