#!/usr/bin/env bash
# Builds a signed, notarised WattMeter and publishes it as a GitHub release.
#
# Needs, once per Mac:
#   - a "Developer ID Application" certificate in the keychain
#   - notary credentials: xcrun notarytool store-credentials wattmeter-notary
#   - gh, signed in with access to the repository
#
# Usage: bump VERSION, commit, then ./release.sh
#   NOTARY_PROFILE=name    keychain profile to use (default wattmeter-notary)
#   SIGN_IDENTITY=...      certificate to use (default: the first Developer ID Application)
#   SKIP_PUBLISH=1         stop after notarising; leave the zip in dist/
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")" && pwd)"
cd "${ROOT_DIR}"
VERSION="$(tr -d '[:space:]' < VERSION)"
TAG="v${VERSION}"
NOTARY_PROFILE="${NOTARY_PROFILE:-wattmeter-notary}"
SIGN_IDENTITY="${SIGN_IDENTITY:-$(security find-identity -v -p codesigning | sed -n 's/.*"\(Developer ID Application: [^"]*\)".*/\1/p' | head -1)}"
DIST_DIR="${ROOT_DIR}/dist"
STAGE_DIR="$(mktemp -d)"
ZIP_PATH="${DIST_DIR}/WattMeter-${VERSION}.zip"
trap 'rm -rf "${STAGE_DIR}"' EXIT

if [[ -z "${SIGN_IDENTITY}" ]]; then
    echo "No Developer ID Application certificate found in the keychain." >&2
    exit 1
fi
if [[ -n "$(git status --porcelain)" ]]; then
    echo "Commit or stash your changes first, so the release matches a commit." >&2
    exit 1
fi
if [[ -z "${SKIP_PUBLISH:-}" ]] && gh release view "${TAG}" >/dev/null 2>&1; then
    echo "Release ${TAG} already exists. Bump VERSION first." >&2
    exit 1
fi

echo "==> Building and signing ${VERSION}"
INSTALL_DIR="${STAGE_DIR}" SIGN_IDENTITY="${SIGN_IDENTITY}" ./build.sh
APP="${STAGE_DIR}/WattMeter.app"
codesign --verify --strict --verbose=2 "${APP}"

echo "==> Notarising (this usually takes a few minutes)"
mkdir -p "${DIST_DIR}"
SUBMIT_ZIP="${STAGE_DIR}/submit.zip"
ditto -c -k --keepParent "${APP}" "${SUBMIT_ZIP}"
xcrun notarytool submit "${SUBMIT_ZIP}" --keychain-profile "${NOTARY_PROFILE}" --wait

echo "==> Stapling and packaging"
xcrun stapler staple "${APP}"
spctl --assess --type execute --verbose=2 "${APP}"
rm -f "${ZIP_PATH}"
ditto -c -k --keepParent "${APP}" "${ZIP_PATH}"
shasum -a 256 "${ZIP_PATH}"

if [[ -n "${SKIP_PUBLISH:-}" ]]; then
    echo "Built ${ZIP_PATH} (not published)."
    exit 0
fi

echo "==> Publishing ${TAG}"
git push origin HEAD
gh release create "${TAG}" "${ZIP_PATH}" \
    --target "$(git rev-parse HEAD)" \
    --title "WattMeter ${VERSION}" \
    --generate-notes
echo "Published: $(gh release view "${TAG}" --json url --jq .url)"
