#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
VERSION="1.5.3.4"
if [[ "$VERSION" =~ ^([0-9]+\.[0-9]+\.[0-9]+)(\.[0-9]+)?$ ]]; then
  BUNDLE_SHORT_VERSION="${BASH_REMATCH[1]}"
else
  printf 'Invalid app release version: %s\n' "$VERSION" >&2
  exit 64
fi
BUILD_NUM="45"
APP_NAME="WetShaveJournal"
ARCH_TAG="arm64"
SYS_APP="/Applications/${APP_NAME}.app"

INSTALL=0
case "${1:-}" in
  "") : ;;
  --install) INSTALL=1 ;;
  -h|--help) printf '%s\n' "Usage: bash build.sh [--install]" "Default: package only; --install additionally replaces ${SYS_APP} after verification."; exit 0 ;;
  *) printf 'Unknown argument: %s\n' "$1" >&2; exit 64 ;;
esac
if [ "$#" -gt 1 ] || { [ "$INSTALL" -eq 1 ] && [ "${WSJ_SKIP_INSTALL:-0}" = "1" ]; }; then
  printf '%s\n' "Invalid arguments or --install conflicts with WSJ_SKIP_INSTALL=1." >&2
  exit 64
fi

TEMP_BASE="${TMPDIR:-/tmp}"
WORK_ROOT="$(mktemp -d "${TEMP_BASE%/}/wsj-build.XXXXXXXX")"
STAGE_DIR="$WORK_ROOT/app"
DMG_STAGE_DIR="$WORK_ROOT/dmg"
APP="$STAGE_DIR/${APP_NAME}.app"
OUTPUT_LOCK=""
RELEASE_LOCK=""
cleanup() {
  if [ -n "$RELEASE_LOCK" ]; then rmdir "$RELEASE_LOCK" || true; fi
  if [ -n "$OUTPUT_LOCK" ]; then rmdir "$OUTPUT_LOCK" || true; fi
  rm -rf "$WORK_ROOT"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# A local install must not silently change an established signing identity.
# macOS synthesizes a version-specific cdhash requirement for old ad-hoc builds.
check_local_replacement() {
  local current="$1" replacement="$2" requirement
  if /usr/bin/pgrep -x "$APP_NAME" >/dev/null; then
    echo "请先在旧版中保存 API Key 并退出应用，再安装本地更新。安装包已保留。" >&2
    return 1
  fi
  [ -d "$current" ] || return 0
  requirement="$(/usr/bin/codesign -d -r- "$current" 2>&1 | sed -n -E 's/^(# )?designated => //p')" || return 1
  case "$requirement" in
    'cdhash '*) return 0 ;; # First migration from an ad-hoc build.
    '') echo "无法确认旧版签名，已保留旧版。" >&2; return 1 ;;
  esac
  if ! /usr/bin/codesign --verify --strict -R "=$requirement" "$replacement" 2>/dev/null; then
    echo "新版本签名与已安装版本不匹配，可能影响钥匙串访问。已保留旧版，请检查签名设置。" >&2
    return 1
  fi
}

# Copy and verify on the destination volume before moving an existing app.
# In case replacement (or interruption) fails, restore the previous app or
# keep its verified path visible for manual recovery. Never overwrite twice.
publish_app_copy() (
  set -e
  local source="$1" destination="$2" staging previous candidate lock lock_acquired=0 committed=0
  if [ -L "$destination" ] || { [ -e "$destination" ] && [ ! -d "$destination" ]; }; then
    printf 'Refusing to replace unexpected path: %s\n' "$destination" >&2
    return 1
  fi
  staging="$(mktemp -d "$(dirname "$destination")/.${APP_NAME}.replace.XXXXXXXX")"
  previous="$staging/previous.app"
  candidate="$staging/${APP_NAME}.app"
  lock="${destination}.replace-lock"
  finish_replacement() {
    if [ "$committed" -eq 0 ] && [ -d "$previous" ]; then
      if [ ! -e "$destination" ] && [ ! -L "$destination" ] && mv -h "$previous" "$destination"; then
        printf 'Replacement interrupted; previous app restored at %s\n' "$destination" >&2
      else
        printf 'Previous app retained for recovery: %s\n' "$previous" >&2
      fi
    fi
    if [ "$committed" -eq 1 ] || [ ! -d "$previous" ]; then rm -rf "$staging" || true; fi
    if [ "$lock_acquired" -eq 1 ]; then rmdir "$lock" || true; fi
  }
  trap finish_replacement EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM
  if ! mkdir "$lock"; then
    printf 'Another process is replacing %s; left it untouched.\n' "$destination" >&2
    return 1
  fi
  lock_acquired=1
  ditto "$source" "$candidate" || return 1
  codesign --verify --deep --strict "$candidate" || return 1
  if [ "$(plutil -extract WSJReleaseVersion raw "$candidate/Contents/Info.plist")" != "$VERSION" ] ||
     [ "$(plutil -extract CFBundleVersion raw "$candidate/Contents/Info.plist")" != "$BUILD_NUM" ]; then
    printf 'Refusing to install an unexpected app version: %s\n' "$candidate" >&2
    return 1
  fi
  if [ -L "$destination" ] || { [ -e "$destination" ] && [ ! -d "$destination" ]; }; then
    printf 'Unexpected path during replacement: %s\n' "$destination" >&2
    return 1
  fi
  if [ "$destination" = "$SYS_APP" ]; then
    check_local_replacement "$destination" "$candidate" || return 1
  fi
  if [ -d "$destination" ]; then mv -h "$destination" "$previous" || return 1; fi
  mv -h "$candidate" "$destination" || return 1
  committed=1
)
DRIVE_BACKUP_DIR="$(dirname "$(dirname "$SCRIPT_DIR")")/Backup"
if [ ! -d "$DRIVE_BACKUP_DIR" ]; then
  DRIVE_BACKUP_DIR="$(dirname "$SCRIPT_DIR")/WetShaveJournal_Backup"
fi
if [ -n "${WSJ_DATA_DIR:-}" ]; then
  OUTPUT_APP_DIR="${WSJ_OUTPUT_APP_DIR:-$WSJ_DATA_DIR}"
  OUTPUT_REL_DIR="${WSJ_OUTPUT_REL_DIR:-$WSJ_DATA_DIR}"
elif [ -d "$DRIVE_BACKUP_DIR" ]; then
  OUTPUT_APP_DIR="${WSJ_OUTPUT_APP_DIR:-$DRIVE_BACKUP_DIR/App}"
  OUTPUT_REL_DIR="${WSJ_OUTPUT_REL_DIR:-$DRIVE_BACKUP_DIR/Releases}"
else
  FALLBACK_DIR="$HOME/Library/Application Support/WetShaveJournal"
  OUTPUT_APP_DIR="${WSJ_OUTPUT_APP_DIR:-$FALLBACK_DIR}"
  OUTPUT_REL_DIR="${WSJ_OUTPUT_REL_DIR:-$FALLBACK_DIR}"
fi
TMP_BIN="$WORK_ROOT/WetShaveJournal"
TMP_UPDATER_BIN="$WORK_ROOT/WetShaveJournalUpdater"
TMP_CACHE="$WORK_ROOT/swift-module-cache"
SDK_PATH="${WSJ_SDK_PATH:-$(xcrun --sdk macosx --show-sdk-path)}"

# 显式发布签名与 CI 保持原流程。本地使用同一开发签名，避免每次编译都改变钥匙串识别的应用身份。
#   WSJ_APP_SIGN_IDENTITY="Developer ID Application: ..."
#   WSJ_NOTARY_PROFILE="AC_PASSWORD_PROFILE"
APP_SIGN_IDENTITY="${WSJ_APP_SIGN_IDENTITY:--}"
NOTARY_PROFILE="${WSJ_NOTARY_PROFILE:-}"
LOCAL_DEVELOPMENT=0
SIGNING_DESCRIPTION="ad-hoc"
if [ "$APP_SIGN_IDENTITY" != "-" ]; then
  SIGNING_DESCRIPTION="explicit release identity"
elif [ -z "${WSJ_APP_SIGN_IDENTITY:-}" ] && [ -z "${CI:-}" ] && [ -z "$NOTARY_PROFILE" ]; then
  # Choose only an unambiguous Apple Development identity. Never pick a team at random.
  development_id="$(/usr/bin/security find-identity -v -p codesigning 2>/dev/null |
    awk '/"Apple Development: / { count++; id=$2 } END { if (count == 1) print id }')" || development_id=""
  if [[ "$development_id" =~ ^[0-9a-fA-F]{40}$ ]]; then
    APP_SIGN_IDENTITY="$development_id"
    LOCAL_DEVELOPMENT=1
    SIGNING_DESCRIPTION="Apple Development (local use only)"
  else
    echo "未找到唯一的本机开发签名。临时签名可能导致更新后需要重新授权钥匙串。" >&2
  fi
fi

# Workspace runners may already sandbox the compiler and reject a nested Swift macro sandbox.
SWIFT_PLUGIN_FLAGS=()
if [ "${WSJ_SWIFT_DISABLE_PLUGIN_SANDBOX:-0}" = "1" ]; then
  SWIFT_PLUGIN_FLAGS=(-Xfrontend -disable-sandbox)
fi

mkdir -p "$TMP_CACHE"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Helpers" "$APP/Contents/Resources"

echo "[1/5] Compiling WetShaveJournal v${VERSION} (Build ${BUILD_NUM}) & Updater Helper..."
xcrun --sdk macosx swiftc -O -swift-version 5 -parse-as-library -target arm64-apple-macosx26.0 \
  -sdk "$SDK_PATH" \
  -module-cache-path "$TMP_CACHE" \
  ${SWIFT_PLUGIN_FLAGS[@]+"${SWIFT_PLUGIN_FLAGS[@]}"} \
  -framework SwiftUI -framework Charts -framework AppKit -framework Foundation -framework UniformTypeIdentifiers -framework Security \
  "$SCRIPT_DIR/Sources/WetShaveJournal/"*.swift \
  -o "$TMP_BIN"

xcrun --sdk macosx swiftc -O -swift-version 5 -target arm64-apple-macosx26.0 \
  -sdk "$SDK_PATH" \
  -module-cache-path "$TMP_CACHE" \
  ${SWIFT_PLUGIN_FLAGS[@]+"${SWIFT_PLUGIN_FLAGS[@]}"} \
  -framework Foundation \
  "$SCRIPT_DIR/Sources/WetShaveJournalUpdater/main.swift" \
  -o "$TMP_UPDATER_BIN"

echo "[2/5] Updating app bundle resources & Info.plist..."
cp "$TMP_BIN" "$APP/Contents/MacOS/WetShaveJournal"
chmod +x "$APP/Contents/MacOS/WetShaveJournal"
cp "$TMP_UPDATER_BIN" "$APP/Contents/Helpers/WetShaveJournalUpdater"
chmod +x "$APP/Contents/Helpers/WetShaveJournalUpdater"
cp "$SCRIPT_DIR/Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
cp "$SCRIPT_DIR/Resources/read-notes.js" "$APP/Contents/Resources/read-notes.js"
cp "$SCRIPT_DIR/Sources/WetShaveJournal/Resources/sotd_placeholder.png" "$APP/Contents/Resources/"
if [ -d "$SCRIPT_DIR/Resources/BrandLogos" ]; then
  rm -rf "$APP/Contents/Resources/BrandLogos"
  cp -R "$SCRIPT_DIR/Resources/BrandLogos" "$APP/Contents/Resources/BrandLogos"
  find "$APP/Contents/Resources/BrandLogos" -name ".DS_Store" -delete
fi

cat << EOF > "$APP/Contents/Info.plist"
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key><string>WetShaveJournal</string>
    <key>CFBundleIdentifier</key><string>com.personal.wetshavejournal</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleName</key><string>${APP_NAME}</string>
    <key>CFBundleDisplayName</key><string>${APP_NAME}</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundleShortVersionString</key><string>${BUNDLE_SHORT_VERSION}</string>
    <key>CFBundleVersion</key><string>${BUILD_NUM}</string>
    <key>WSJReleaseVersion</key><string>${VERSION}</string>
    <key>LSMinimumSystemVersion</key><string>26.0</string>
    <key>NSAppleEventsUsageDescription</key><string>读取你的 SOTD 备忘录表格并生成本地日记。</string>
</dict>
</plist>
EOF

echo "[3/5] Signing ${APP} ($SIGNING_DESCRIPTION)..."
touch "$APP"
if [ "$LOCAL_DEVELOPMENT" -eq 1 ]; then
  codesign --force --timestamp=none --sign "$APP_SIGN_IDENTITY" --identifier com.personal.wetshavejournal.updater "$APP/Contents/Helpers/WetShaveJournalUpdater"
  codesign --force --timestamp=none --sign "$APP_SIGN_IDENTITY" "$APP"
elif [ "$APP_SIGN_IDENTITY" = "-" ]; then
  codesign --force --deep --sign - "$APP"
else
  codesign --force --deep --options runtime --timestamp --sign "$APP_SIGN_IDENTITY" "$APP"
fi
codesign --verify --deep --strict "$APP"

echo "[4/5] Packaging .app, .zip, .dmg in a private staging directory..."
ZIP_NAME="${APP_NAME}-${VERSION}-${ARCH_TAG}.zip"
DMG_NAME="${APP_NAME}-${VERSION}-${ARCH_TAG}.dmg"
SRC_ZIP_NAME="${APP_NAME}-${VERSION}-source.zip"
ZIP_PATH="$WORK_ROOT/$ZIP_NAME"
DMG_PATH="$WORK_ROOT/$DMG_NAME"
SRC_ZIP_PATH="$WORK_ROOT/$SRC_ZIP_NAME"

ditto -c -k --sequesterRsrc --keepParent "$APP" "$ZIP_PATH"

mkdir -p "$DMG_STAGE_DIR"
ditto "$APP" "$DMG_STAGE_DIR/${APP_NAME}.app"
ln -s /Applications "$DMG_STAGE_DIR/Applications"
# Finder 图标视图预设：应用在左，Applications 拖拽目标在右。
cp "$SCRIPT_DIR/Resources/InstallerWindow.dsstore" "$DMG_STAGE_DIR/.DS_Store"

if ! hdiutil create \
  -volname "${APP_NAME} ${VERSION}" \
  -srcfolder "$DMG_STAGE_DIR" \
  -ov \
  -format UDZO \
  "$DMG_PATH"; then
  # Source-folder creation needs a disk device. Build the HFS+ image without mounting it.
  HYBRID_DMG="${DMG_STAGE_DIR}.hybrid.dmg"
  hdiutil makehybrid -hfs -hfs-volume-name "${APP_NAME} ${VERSION}" \
    -ov -o "$HYBRID_DMG" "$DMG_STAGE_DIR"
  hdiutil convert "$HYBRID_DMG" -format UDZO -ov -o "$DMG_PATH"
  rm -f "$HYBRID_DMG"
fi
rm -rf "$DMG_STAGE_DIR"

if [ "$LOCAL_DEVELOPMENT" -eq 0 ] && [ "$APP_SIGN_IDENTITY" != "-" ]; then
  codesign --force --timestamp --sign "$APP_SIGN_IDENTITY" "$DMG_PATH"
fi

if [ -n "$NOTARY_PROFILE" ] && [ "$APP_SIGN_IDENTITY" != "-" ]; then
  echo "Submitting ${DMG_PATH} for Apple notarization (profile: ${NOTARY_PROFILE})..."
  xcrun notarytool submit "$DMG_PATH" --keychain-profile "$NOTARY_PROFILE" --wait
  xcrun stapler staple "$DMG_PATH"
fi

echo "[5/5] Packaging clean source archive..."
TMP_SRC="$WORK_ROOT/${APP_NAME}-${VERSION}-source"
mkdir -p "$TMP_SRC"
cp "$SCRIPT_DIR/Package.swift" "$SCRIPT_DIR/build.sh" "$TMP_SRC/"
[ -f "$SCRIPT_DIR/CHANGES_v1.1.0.md" ] && cp "$SCRIPT_DIR/CHANGES_v1.1.0.md" "$TMP_SRC/"
if [ -f "$SCRIPT_DIR/../RELEASE_NOTES.md" ]; then
  cp "$SCRIPT_DIR/../RELEASE_NOTES.md" "$TMP_SRC/"
elif [ -f "$SCRIPT_DIR/RELEASE_NOTES.md" ]; then
  cp "$SCRIPT_DIR/RELEASE_NOTES.md" "$TMP_SRC/"
fi
cp -R "$SCRIPT_DIR/Sources" "$TMP_SRC/Sources"
cp -R "$SCRIPT_DIR/Resources" "$TMP_SRC/Resources"
[ -d "$SCRIPT_DIR/Tests" ] && cp -R "$SCRIPT_DIR/Tests" "$TMP_SRC/Tests"
find "$TMP_SRC" -name ".DS_Store" -delete
ditto -c -k --sequesterRsrc --keepParent "$TMP_SRC" "$SRC_ZIP_PATH"

unzip -tq "$ZIP_PATH"
unzip -tq "$SRC_ZIP_PATH"

# Avoid cross-build interleaving when two invocations share an output path.
mkdir -p "$OUTPUT_APP_DIR" "$OUTPUT_REL_DIR"
OUTPUT_APP_DIR="$(cd -- "$OUTPUT_APP_DIR" && pwd -P)"
OUTPUT_REL_DIR="$(cd -- "$OUTPUT_REL_DIR" && pwd -P)"
if [ "$OUTPUT_APP_DIR" = "/Applications" ] || [ "$OUTPUT_REL_DIR" = "/Applications" ]; then
  printf '%s\n' "Choose a packaging output directory outside /Applications. Use --install to install." >&2
  exit 64
fi
APP_LOCK_PATH="$OUTPUT_APP_DIR/.${APP_NAME}.package-lock"
if ! mkdir "$APP_LOCK_PATH"; then
  printf 'Output folder is locked by another build: %s\n' "$OUTPUT_APP_DIR" >&2
  exit 1
fi
OUTPUT_LOCK="$APP_LOCK_PATH"
if [ "$OUTPUT_REL_DIR" != "$OUTPUT_APP_DIR" ]; then
  REL_LOCK_PATH="$OUTPUT_REL_DIR/.${APP_NAME}.package-lock"
  if ! mkdir "$REL_LOCK_PATH"; then
    printf 'Release folder is locked by another build: %s\n' "$OUTPUT_REL_DIR" >&2
    exit 1
  fi
  RELEASE_LOCK="$REL_LOCK_PATH"
fi

publish_archives() (
  set -e
  local output="$1" staging name
  staging="$(mktemp -d "$output/.${APP_NAME}.archives.XXXXXXXX")"
  trap 'rm -rf "$staging"' EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM
  for name in "$ZIP_NAME" "$DMG_NAME" "$SRC_ZIP_NAME"; do
    if [ -L "$output/$name" ] || { [ -e "$output/$name" ] && [ ! -f "$output/$name" ]; }; then
      printf 'Refusing to replace unexpected path: %s\n' "$output/$name" >&2
      return 1
    fi
    cp "$WORK_ROOT/$name" "$staging/$name"
    cmp -s "$WORK_ROOT/$name" "$staging/$name"
  done
  for name in "$ZIP_NAME" "$DMG_NAME" "$SRC_ZIP_NAME"; do
    mv -f "$staging/$name" "$output/$name"
  done
)

publish_archives "$OUTPUT_APP_DIR"
if [ "$OUTPUT_REL_DIR" != "$OUTPUT_APP_DIR" ]; then
  publish_archives "$OUTPUT_REL_DIR"
fi
publish_app_copy "$APP" "$OUTPUT_APP_DIR/${APP_NAME}.app"
ZIP_PATH="$OUTPUT_APP_DIR/$ZIP_NAME"
DMG_PATH="$OUTPUT_APP_DIR/$DMG_NAME"
SRC_ZIP_PATH="$OUTPUT_APP_DIR/$SRC_ZIP_NAME"

if [ "$INSTALL" -eq 1 ]; then
  publish_app_copy "$APP" "$SYS_APP"
  echo "Installed $SYS_APP (v${VERSION}, Build ${BUILD_NUM})."
else
  echo "Packaging only; the installed app was left untouched."
fi

echo ""
echo "Build & packaging complete (v${VERSION}, Build ${BUILD_NUM}):"
echo "  Signing: $SIGNING_DESCRIPTION"
echo "  App:     $OUTPUT_APP_DIR/${APP_NAME}.app"
echo "  Zip:     $ZIP_PATH"
echo "  Dmg:     $DMG_PATH"
echo "  Source:  $SRC_ZIP_PATH"
echo ""
echo "SHA-256 checksums:"
shasum -a 256 "$DMG_PATH" "$ZIP_PATH" "$SRC_ZIP_PATH"
