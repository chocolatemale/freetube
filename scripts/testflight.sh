#!/usr/bin/env bash
# Archive, sign for App Store Connect and upload a TestFlight build.
#
# Defaults match the paid Individual team that already ships 一一 (see poems/AGENTS.md).
# Override any of these if you are signing with a different team or key.
#
#   scripts/testflight.sh
#
#   DEVELOPMENT_TEAM=XXXXXXXXXX ASC_KEY_ID=ABCDEFGHIJ \
#   ASC_ISSUER_ID=00000000-0000-0000-0000-000000000000 \
#   ASC_KEY_PATH=~/.appstoreconnect/private_keys/AuthKey_ABCDEFGHIJ.p8 \
#   scripts/testflight.sh
#
# One-time setup in App Store Connect (https://appstoreconnect.apple.com):
#   1. Users and Access › Integrations › Team Keys: create a key with the "App Manager" role.
#      Download the .p8 once, note Key ID and Issuer ID.
#   2. Apps › "+" › New App — the API on this account cannot CREATE apps (GET/UPDATE only).
#      Platform iOS, bundle ID `xyz.freetube.app`, unique name (e.g. "freetube.app"),
#      SKU `freetube-xyz`. Without this record the upload fails with
#      "No suitable application records were found".
#   3. After the first upload finishes processing (~10 min), TestFlight › Internal Testing: add a
#      group and testers. Internal testers must be members of your App Store Connect team
#      (Users and Access › "+", role Developer or App Manager); up to 100, no Apple review.
#      External testing / public links go through Beta App Review, which this kind of app is
#      unlikely to pass — keep it internal.
#
# Automatic signing with the API key creates the Apple Distribution certificate and the App
# Store provisioning profile on demand (-allowProvisioningUpdates). MARKETING_VERSION is 1.1
# because TestFlight already shipped 1.0.20260917; a later 1.0 is treated as older and hidden.
# The build number is the UTC timestamp so every upload is unique.
set -euo pipefail

cd "$(dirname "$0")/.."
DEVELOPMENT_TEAM="${DEVELOPMENT_TEAM:-8A52V3MFHD}"
ASC_KEY_ID="${ASC_KEY_ID:-X3HPUJ2HZ6}"
ASC_ISSUER_ID="${ASC_ISSUER_ID:-ea3f9eb6-9efb-4a16-aadb-3d659f3d7553}"
ASC_KEY_PATH="${ASC_KEY_PATH:-$HOME/.appstoreconnect/private_keys/AuthKey_${ASC_KEY_ID}.p8}"
[[ -f "$ASC_KEY_PATH" ]] || { echo "API key not found at $ASC_KEY_PATH"; exit 1; }

BUILD_NUMBER="$(date -u +%Y%m%d%H%M)"
OUT="$HOME/Library/Developer/Xcode/Archives/FreeTube-TestFlight"
mkdir -p "$OUT"
ARCHIVE="$OUT/FreeTube-$BUILD_NUMBER.xcarchive"
EXPORT_DIR="$OUT/export-$BUILD_NUMBER"
# Reuse the checkout that already has the Xcode 27 LNPopupController header-path patch.
# A fresh DerivedData re-resolves the package and the archive fails. See AGENTS.md.
DERIVED="${DERIVED:-$HOME/Library/Developer/Xcode/DerivedData/FreeTube-eywdjbqyvkyzspczlwloasunrlwr}"
# Archive/export must use the Xcode-logged-in Apple ID. Passing the ASC API key here
# triggers "Cloud signing permission error" — this key cannot mint cloud-managed
# Distribution certificates. altool upload is the only step that uses the key.
SIGN=(-allowProvisioningUpdates)

echo "== Archiving build $BUILD_NUMBER"
xcodebuild archive \
  -project FreeTube/FreeTube.xcodeproj \
  -scheme FreeTube \
  -configuration Release \
  -destination "generic/platform=iOS" \
  -archivePath "$ARCHIVE" \
  -derivedDataPath "$DERIVED" \
  "${SIGN[@]}" \
  CODE_SIGN_STYLE=Automatic \
  DEVELOPMENT_TEAM="$DEVELOPMENT_TEAM" \
  MARKETING_VERSION=1.1 \
  CURRENT_PROJECT_VERSION="$BUILD_NUMBER" \
  | grep -E '(error: |warning: .*(sign|provision)|\*\* ARCHIVE)' || true
[[ -d "$ARCHIVE" ]] || { echo "Archive failed."; exit 1; }

PLIST="$OUT/export-options.plist"
cat > "$PLIST" <<PL
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>method</key><string>app-store-connect</string>
  <key>destination</key><string>export</string>
  <key>teamID</key><string>$DEVELOPMENT_TEAM</string>
  <key>signingStyle</key><string>automatic</string>
  <key>uploadSymbols</key><true/>
</dict></plist>
PL

echo "== Exporting App Store IPA"
xcodebuild -exportArchive \
  -archivePath "$ARCHIVE" \
  -exportOptionsPlist "$PLIST" \
  -exportPath "$EXPORT_DIR" \
  "${SIGN[@]}" \
  | grep -E '(error: |\*\* EXPORT)' || true
IPA="$(find "$EXPORT_DIR" -maxdepth 1 -name '*.ipa' -print -quit)"
[[ -n "$IPA" ]] || { echo "Export failed."; exit 1; }

echo "== Uploading $IPA"
xcrun altool --upload-app --type ios --file "$IPA" \
  --apiKey "$ASC_KEY_ID" --apiIssuer "$ASC_ISSUER_ID"

APP_ID="${APP_ID:-6812986341}"
GROUP_ID="${GROUP_ID:-6a370cb9-8987-4e1f-920b-688f334e17f2}"
echo "== Attaching $BUILD_NUMBER to Internal as soon as App Store Connect lists it"
python3 - "$ASC_KEY_ID" "$ASC_ISSUER_ID" "$ASC_KEY_PATH" "$APP_ID" "$BUILD_NUMBER" "$GROUP_ID" <<'PY'
import json, sys, time, urllib.request
from pathlib import Path
import jwt

key_id, issuer, key_path, app_id, build_number, group_id = sys.argv[1:]
private_key = Path(key_path).read_text()

def mint():
    now = int(time.time())
    return jwt.encode(
        {"iss": issuer, "iat": now, "exp": now + 20 * 60, "aud": "appstoreconnect-v1"},
        private_key,
        algorithm="ES256",
        headers={"kid": key_id, "typ": "JWT"},
    )

token = mint()
token_iat = time.time()

def api(method, path, body=None):
    global token, token_iat
    if time.time() - token_iat > 15 * 60:
        token = mint()
        token_iat = time.time()
    req = urllib.request.Request(
        f"https://api.appstoreconnect.apple.com{path}",
        data=None if body is None else json.dumps(body).encode(),
        method=method,
        headers={"Authorization": f"Bearer {token}", "Content-Type": "application/json"},
    )
    try:
        with urllib.request.urlopen(req) as resp:
            raw = resp.read().decode()
            return resp.status, json.loads(raw) if raw.strip() else {}
    except urllib.error.HTTPError as e:
        raw = e.read().decode()
        e.close()
        try:
            parsed = json.loads(raw) if raw.strip() else {"raw": raw}
        except Exception:
            parsed = {"raw": raw}
        return e.code, parsed

# Attach as soon as the build exists. Waiting for VALID first lets auto-notify
# fire while the build is still ungrouped, so Internal testers get no push.
deadline = time.time() + 25 * 60
build_id = None
attached = False
while time.time() < deadline:
    status, payload = api(
        "GET",
        f"/v1/builds?filter[app]={app_id}&filter[version]={build_number}"
        "&fields[builds]=version,processingState",
    )
    items = payload.get("data") or []
    if items:
        build_id = items[0]["id"]
        state = items[0]["attributes"]["processingState"]
        print(time.strftime("%H:%M:%S"), "found", build_id, state, flush=True)
        if not attached:
            attach_status, attach_payload = api(
                "POST",
                f"/v1/betaGroups/{group_id}/relationships/builds",
                {"data": [{"type": "builds", "id": build_id}]},
            )
            print("attach_status", attach_status, flush=True)
            if attach_status == 409:
                # A conflict may mean "already attached" OR "still processing".
                # Confirm membership instead of permanently suppressing retries.
                # Read from the group side: this account rejects the inverse
                # /builds/{id}/relationships/betaGroups endpoint with HTTP 403.
                relation_path = f"/v1/betaGroups/{group_id}/relationships/builds?limit=200"
                while relation_path:
                    relation_status, relation = api("GET", relation_path)
                    if relation_status != 200:
                        break
                    attached = any(item.get("id") == build_id for item in relation.get("data", []))
                    if attached:
                        break
                    next_url = relation.get("links", {}).get("next") or ""
                    prefix = "https://api.appstoreconnect.apple.com"
                    relation_path = next_url[len(prefix):] if next_url.startswith(prefix + "/") else None
            elif attach_status in (200, 201, 204):
                attached = True
            else:
                print(json.dumps(attach_payload, indent=2))
                raise SystemExit(f"attach failed {attach_status}")
        if state == "VALID" and attached:
            break
        if state in {"FAILED", "INVALID"}:
            raise SystemExit(f"Build processing {state}")
    else:
        print(time.strftime("%H:%M:%S"), "not listed yet", status, flush=True)
    time.sleep(20)
else:
    raise SystemExit("Timed out waiting for the build to appear")

deadline = time.time() + 15 * 60
while time.time() < deadline:
    status, payload = api(
        "GET",
        f"/v1/builds/{build_id}?include=buildBetaDetail"
        "&fields[buildBetaDetails]=internalBuildState,autoNotifyEnabled",
    )
    details = {}
    for item in payload.get("included") or []:
        if item.get("type") == "buildBetaDetails":
            details = item.get("attributes") or {}
    internal = details.get("internalBuildState")
    print(time.strftime("%H:%M:%S"), "internal", internal, flush=True)
    if internal == "IN_BETA_TESTING":
        print("DONE", build_number, build_id)
        break
    time.sleep(15)
else:
    raise SystemExit("attached but not yet IN_BETA_TESTING")
PY
