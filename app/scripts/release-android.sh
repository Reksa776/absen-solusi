#!/usr/bin/env bash
set -euo pipefail

# Rilis APK Android: naikkan versi di pubspec.yaml, verifikasi, build release,
# unggah APK + version.json ke server secara atomik, lalu cek endpoint publik.
#
# Contoh:
#   bash scripts/release-android.sh --bump-build --changelog "Perbaikan bug."
#   bash scripts/release-android.sh --version 1.5.1 --build 25 --changelog "Rilis baru."

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
MOBILE_DIR="$ROOT/apps/mobile"
PUBSPEC="$MOBILE_DIR/pubspec.yaml"

RELEASE_HOST="${RELEASE_HOST:-solusi@192.168.18.70}"
RELEASE_DIR="${RELEASE_DIR:-/home/solusi/absen-solusi/app/storage/releases}"
RELEASE_WEB_URL="${RELEASE_WEB_URL:-http://192.168.18.70:3000}"

VERSION=""
BUILD=""
BUMP_BUILD=0
CHANGELOG=""
FORCE_UPDATE=0
SKIP_UPLOAD=0

usage() {
  cat <<'EOF'
Pemakaian: bash scripts/release-android.sh [opsi]

Opsi versi:
  --bump-build            Naikkan buildNumber +1, versionName tetap.
  --version X.Y.Z         Set versionName (build ikut naik +1 bila --build tidak ada).
  --build N               Set buildNumber secara eksplisit (harus > build saat ini).
  --changelog "Teks"      Catatan rilis untuk version.json (default: pertahankan yang lama).
  --force-update          Tandai forceUpdate=true di version.json.

Opsi server:
  --host USER@HOST        Default: solusi@192.168.18.70 (atau env RELEASE_HOST).
  --remote-dir PATH       Default: /home/solusi/absen-solusi/app/storage/releases.
  --url URL               Default: http://192.168.18.70:3000.
  --skip-upload           Hanya build + verifikasi APK lokal (tanpa unggah/curl).

Opsi lain:
  -h, --help              Tampilkan bantuan ini.
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --bump-build) BUMP_BUILD=1; shift ;;
    --version)
      VERSION="${2:?--version membutuhkan nilai}"
      shift 2
      ;;
    --version=*)
      VERSION="${1#*=}"
      shift
      ;;
    --build)
      BUILD="${2:?--build membutuhkan nilai}"
      shift 2
      ;;
    --build=*)
      BUILD="${1#*=}"
      shift
      ;;
    --changelog)
      CHANGELOG="${2:?--changelog membutuhkan nilai}"
      shift 2
      ;;
    --changelog=*)
      CHANGELOG="${1#*=}"
      shift
      ;;
    --force-update) FORCE_UPDATE=1; shift ;;
    --host)
      RELEASE_HOST="${2:?--host membutuhkan nilai}"
      shift 2
      ;;
    --remote-dir)
      RELEASE_DIR="${2:?--remote-dir membutuhkan nilai}"
      shift 2
      ;;
    --url)
      RELEASE_WEB_URL="${2:?--url membutuhkan nilai}"
      shift 2
      ;;
    --skip-upload) SKIP_UPLOAD=1; shift ;;
    -h | --help)
      usage
      exit 0
      ;;
    *)
      echo "Argumen tidak dikenal: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

[[ -f "$PUBSPEC" ]] || { echo "pubspec.yaml tidak ditemukan: $PUBSPEC" >&2; exit 1; }
command -v flutter >/dev/null 2>&1 || { echo "flutter tidak ditemukan di PATH" >&2; exit 1; }

CURRENT_LINE="$(grep -E '^version:[[:space:]]*' "$PUBSPEC" | sed -n '1p')"
CURRENT_SPEC="$(printf '%s\n' "$CURRENT_LINE" | sed -E 's/^version:[[:space:]]*([^[:space:]#]+).*/\1/')"
CURRENT_VERSION="${CURRENT_SPEC%%+*}"
CURRENT_BUILD="${CURRENT_SPEC##*+}"
if [[ "$CURRENT_SPEC" != *+* ]] || ! [[ "$CURRENT_BUILD" =~ ^[0-9]+$ ]]; then
  echo "Format version di pubspec.yaml tidak valid: $CURRENT_LINE" >&2
  exit 1
fi

TARGET_VERSION="${VERSION:-$CURRENT_VERSION}"
if ! [[ "$TARGET_VERSION" =~ ^[0-9]+(\.[0-9]+){1,3}$ ]]; then
  echo "versionName tidak valid: $TARGET_VERSION (contoh: 1.5.1)" >&2
  exit 1
fi

TARGET_BUILD=""
if [[ -n "$BUILD" ]]; then
  TARGET_BUILD="$BUILD"
elif [[ "$BUMP_BUILD" -eq 1 ]]; then
  TARGET_BUILD="$((CURRENT_BUILD + 1))"
elif [[ "$TARGET_VERSION" != "$CURRENT_VERSION" ]]; then
  TARGET_BUILD="$((CURRENT_BUILD + 1))"
else
  echo "Tidak ada kenaikan versi. Gunakan --bump-build, --version, atau --build." >&2
  exit 2
fi

if ! [[ "$TARGET_BUILD" =~ ^[1-9][0-9]*$ ]]; then
  echo "buildNumber tidak valid: $TARGET_BUILD" >&2
  exit 1
fi
if ((TARGET_BUILD < CURRENT_BUILD)); then
  echo "buildNumber tidak boleh turun dari build saat ini ($CURRENT_BUILD): $TARGET_BUILD." >&2
  exit 1
fi
if ((TARGET_BUILD == CURRENT_BUILD)) && [[ "$TARGET_VERSION" != "$CURRENT_VERSION" ]]; then
  echo "versionName berubah tanpa kenaikan buildNumber ($CURRENT_BUILD)." >&2
  exit 1
fi

echo "Versi saat ini : $CURRENT_VERSION+$CURRENT_BUILD"
echo "Versi target   : $TARGET_VERSION+$TARGET_BUILD"

sed -i -E "s/^version:[[:space:]]*[^[:space:]#]+/version: ${TARGET_VERSION}+${TARGET_BUILD}/" "$PUBSPEC"
echo "pubspec.yaml diperbarui."

cd "$MOBILE_DIR"
if [[ ! -f .env ]]; then
  echo "File apps/mobile/.env tidak ada; salin dari .env.example lalu isi URL API." >&2
  exit 1
fi

echo "==> flutter pub get"
flutter pub get
echo "==> flutter analyze"
flutter analyze
echo "==> flutter test"
flutter test
echo "==> flutter build apk --release --no-pub"
flutter build apk --release --no-pub

APK="$MOBILE_DIR/build/app/outputs/flutter-apk/app-release.apk"
[[ -f "$APK" ]] || { echo "APK hasil build tidak ditemukan: $APK" >&2; exit 1; }

APK_SHA="$(sha256sum "$APK" | awk '{print $1}')"
APK_SIZE="$(stat -c %s "$APK")"
echo "APK   : $APK"
echo "Ukuran: $APK_SIZE byte"
echo "SHA256: $APK_SHA"

AAPT2="${AAPT2:-}"
if [[ -z "$AAPT2" ]]; then
  if command -v aapt2 >/dev/null 2>&1; then
    AAPT2="$(command -v aapt2)"
  elif [[ -n "${ANDROID_HOME:-}" && -d "$ANDROID_HOME/build-tools" ]]; then
    AAPT2="$(find "$ANDROID_HOME/build-tools" -maxdepth 2 -type f -name aapt2 2>/dev/null | sort -V | tail -n 1 || true)"
  elif [[ -n "${ANDROID_SDK_ROOT:-}" && -d "$ANDROID_SDK_ROOT/build-tools" ]]; then
    AAPT2="$(find "$ANDROID_SDK_ROOT/build-tools" -maxdepth 2 -type f -name aapt2 2>/dev/null | sort -V | tail -n 1 || true)"
  fi
fi
if [[ -n "$AAPT2" && -x "$AAPT2" ]]; then
  BADGING="$("$AAPT2" dump badging "$APK" | sed -n '1p')"
  APK_VERSION_NAME="$(printf '%s\n' "$BADGING" | sed -nE "s/.*versionName='([^']*)'.*/\1/p")"
  APK_VERSION_CODE="$(printf '%s\n' "$BADGING" | sed -nE "s/.*versionCode='([^']*)'.*/\1/p")"
  echo "Badging APK: versionName=$APK_VERSION_NAME versionCode=$APK_VERSION_CODE"
  if [[ "$APK_VERSION_NAME" != "$TARGET_VERSION" || "$APK_VERSION_CODE" != "$TARGET_BUILD" ]]; then
    echo "Versi APK tidak cocok dengan target ($TARGET_VERSION+$TARGET_BUILD)." >&2
    exit 1
  fi
else
  echo "PERINGATAN: aapt2 tidak ditemukan; verifikasi versionName/versionCode dilewati." >&2
fi

if [[ "$SKIP_UPLOAD" -eq 1 ]]; then
  echo "Rilis lokal selesai (--skip-upload). Versi $TARGET_VERSION+$TARGET_BUILD siap."
  exit 0
fi

command -v ssh >/dev/null 2>&1 || { echo "ssh tidak ditemukan" >&2; exit 1; }
command -v scp >/dev/null 2>&1 || { echo "scp tidak ditemukan" >&2; exit 1; }
command -v curl >/dev/null 2>&1 || { echo "curl tidak ditemukan" >&2; exit 1; }
command -v node >/dev/null 2>&1 || { echo "node tidak ditemukan" >&2; exit 1; }

TMP_DIR="$(mktemp -d)"
SSH_OPTS=(
  -o ConnectTimeout=15
  -o StrictHostKeyChecking=accept-new
  -o ControlMaster=auto
  -o "ControlPath=$TMP_DIR/ssh-%C"
  -o ControlPersist=120
)
cleanup() {
  ssh "${SSH_OPTS[@]}" -O exit "$RELEASE_HOST" >/dev/null 2>&1 || true
  rm -rf "$TMP_DIR"
}
trap cleanup EXIT

echo "==> Ambil manifest lama dari $RELEASE_HOST"
REMOTE_JSON="$(ssh "${SSH_OPTS[@]}" "$RELEASE_HOST" "cat '$RELEASE_DIR/version.json' 2>/dev/null || true")"

MANIFEST_FILE="$TMP_DIR/version.json"
REMOTE_JSON="$REMOTE_JSON" \
RELEASE_CHANGELOG="$CHANGELOG" \
TARGET_VERSION="$TARGET_VERSION" \
TARGET_BUILD="$TARGET_BUILD" \
APK_SHA="$APK_SHA" \
FORCE_UPDATE="$FORCE_UPDATE" \
MANIFEST_FILE="$MANIFEST_FILE" \
node <<'NODE'
const fs = require('fs');
let existing = {};
try {
  const parsed = JSON.parse(process.env.REMOTE_JSON || '{}');
  if (parsed && typeof parsed === 'object' && !Array.isArray(parsed)) existing = parsed;
} catch (_) {}
const changelog = process.env.RELEASE_CHANGELOG && process.env.RELEASE_CHANGELOG.length > 0
  ? process.env.RELEASE_CHANGELOG
  : (typeof existing.changelog === 'string' ? existing.changelog : '');
const downloadUrl = typeof existing.downloadUrl === 'string' && existing.downloadUrl.trim()
  ? existing.downloadUrl.trim()
  : '/api/mobile/apk/latest';
const manifest = {
  latestVersion: process.env.TARGET_VERSION,
  buildNumber: Number(process.env.TARGET_BUILD),
  forceUpdate: process.env.FORCE_UPDATE === '1' ? true : existing.forceUpdate === true,
  changelog,
  downloadUrl,
  sha256: process.env.APK_SHA,
};
fs.writeFileSync(process.env.MANIFEST_FILE, JSON.stringify(manifest, null, 2) + '\n');
NODE

echo "==> Unggah APK dan version.json secara atomik"
ssh "${SSH_OPTS[@]}" "$RELEASE_HOST" "mkdir -p '$RELEASE_DIR'"
scp "${SSH_OPTS[@]}" -q "$APK" "$RELEASE_HOST:$RELEASE_DIR/absensi-mobile.apk.tmp"
scp "${SSH_OPTS[@]}" -q "$MANIFEST_FILE" "$RELEASE_HOST:$RELEASE_DIR/version.json.tmp"
ssh "${SSH_OPTS[@]}" "$RELEASE_HOST" \
  "set -e; cd '$RELEASE_DIR'; mv -f absensi-mobile.apk.tmp absensi-mobile.apk; mv -f version.json.tmp version.json; ls -l absensi-mobile.apk version.json"

echo "==> Verifikasi GET $RELEASE_WEB_URL/api/mobile/app-release"
MANIFEST_RESPONSE="$(curl -fsS --max-time 20 "$RELEASE_WEB_URL/api/mobile/app-release")"
MANIFEST_RESPONSE="$MANIFEST_RESPONSE" \
TARGET_VERSION="$TARGET_VERSION" \
TARGET_BUILD="$TARGET_BUILD" \
APK_SHA="$APK_SHA" \
node <<'NODE'
const manifest = JSON.parse(process.env.MANIFEST_RESPONSE);
const problems = [];
if (manifest.latestVersion !== process.env.TARGET_VERSION) problems.push(`latestVersion=${manifest.latestVersion}`);
if (manifest.versionName !== process.env.TARGET_VERSION) problems.push(`versionName=${manifest.versionName}`);
if (Number(manifest.buildNumber) !== Number(process.env.TARGET_BUILD)) problems.push(`buildNumber=${manifest.buildNumber}`);
if (Number(manifest.versionCode) !== Number(process.env.TARGET_BUILD)) problems.push(`versionCode=${manifest.versionCode}`);
if (manifest.sha256 !== process.env.APK_SHA) problems.push(`sha256=${manifest.sha256}`);
if (problems.length) {
  console.error('Manifest server tidak cocok: ' + problems.join(', '));
  process.exit(1);
}
console.log(`Manifest OK: ${manifest.versionName} build ${manifest.versionCode} sha256 ${manifest.sha256}`);
NODE

echo "==> Verifikasi HEAD $RELEASE_WEB_URL/api/mobile/apk/latest"
HEADERS="$(curl -fsSI --max-time 20 "$RELEASE_WEB_URL/api/mobile/apk/latest")"
STATUS_LINE="$(printf '%s\n' "$HEADERS" | sed -n '1p' | tr -d '\r')"
CONTENT_LENGTH="$(printf '%s\n' "$HEADERS" | tr -d '\r' | awk 'BEGIN { IGNORECASE=1 } /^content-length:/ { sub(/^[^:]*:[[:space:]]*/, ""); print; exit }')"
echo "$STATUS_LINE"
if [[ "$STATUS_LINE" != *" 200"* ]]; then
  echo "Endpoint APK tidak mengembalikan HTTP 200: $STATUS_LINE" >&2
  exit 1
fi
if [[ -n "$CONTENT_LENGTH" && "$CONTENT_LENGTH" != "$APK_SIZE" ]]; then
  echo "Content-Length APK ($CONTENT_LENGTH) tidak sama dengan ukuran file ($APK_SIZE)." >&2
  exit 1
fi
echo "Content-Length: ${CONTENT_LENGTH:-tidak ada}"

echo "Rilis Android selesai: versi $TARGET_VERSION build $TARGET_BUILD"
echo "APK: $APK"
echo "SHA-256: $APK_SHA"
