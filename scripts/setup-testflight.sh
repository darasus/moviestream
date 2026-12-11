#!/usr/bin/env bash
# Store the App Store Connect API key that the pipeline uses to upload the Apple TV app to
# TestFlight, after checking it with Apple.
#
#   ./scripts/setup-testflight.sh path/to/AuthKey_ABC123DEFG.p8
#
# Create the key in App Store Connect → Users and Access → Integrations → Team Keys, with
# the Admin role (Xcode needs it to create the distribution certificate and profile), and
# download the .p8 file; Apple only lets you download it once. The Issuer ID is shown above
# the list of keys. The key is sent straight to `gh secret set`; nothing else is written.
set -euo pipefail

P8="${1:?usage: $0 path/to/AuthKey_KEYID.p8}"
[ -f "$P8" ] || { echo "No such file: $P8" >&2; exit 1; }
REPO="$(gh repo view --json nameWithOwner --jq .nameWithOwner)"

KEY_ID="$(basename "$P8" | sed -n 's/^AuthKey_\([A-Z0-9]\{10\}\)\.p8$/\1/p')"
if [ -z "$KEY_ID" ]; then
  read -rp "Key ID (10 characters, shown next to the key in App Store Connect): " KEY_ID
fi
read -rp "Issuer ID (the UUID above the list of keys): " ISSUER_ID

echo "Checking the key with Apple..."
xcrun notarytool history --key "$P8" --key-id "$KEY_ID" --issuer "$ISSUER_ID" >/dev/null \
  || { echo "Apple rejected key $KEY_ID with issuer $ISSUER_ID" >&2; exit 1; }

gh secret set ASC_KEY_P8 -R "$REPO" <"$P8"
printf '%s' "$KEY_ID" | gh secret set ASC_KEY_ID -R "$REPO"
printf '%s' "$ISSUER_ID" | gh secret set ASC_ISSUER_ID -R "$REPO"
echo "Done: the next v* tag on $REPO uploads the Apple TV app to TestFlight."
