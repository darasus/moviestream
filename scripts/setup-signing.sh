#!/usr/bin/env bash
# Store the Apple signing and notarization secrets that the build pipeline reads, after checking them.
#
#   ./scripts/setup-signing.sh path/to/DeveloperID.p12
#
# The .p12 is your "Developer ID Application" certificate with its private key: in Keychain
# Access, open "My Certificates", right-click it, choose Export, and set a password.
# The app-specific password comes from https://account.apple.com → Sign-In and Security.
# Secrets are read with hidden prompts and sent straight to `gh secret set`; nothing is
# written to disk except a temporary keychain that is deleted on exit.
set -euo pipefail

P12="${1:?usage: $0 path/to/DeveloperID.p12}"
[ -f "$P12" ] || { echo "No such file: $P12" >&2; exit 1; }
REPO="$(gh repo view --json nameWithOwner --jq .nameWithOwner)"

# Import into a throwaway keychain, as CI does, and find the Developer ID identity in it.
TMP="$(mktemp -d)"
KEYCHAIN="$TMP/check.keychain-db"
trap 'security delete-keychain "$KEYCHAIN" 2>/dev/null || true; rm -rf "$TMP"' EXIT
security create-keychain -p check "$KEYCHAIN"
for TRY in 1 2 3; do
  # The password set in Keychain Access's export dialog, not the Mac login password.
  read -rsp "Password set when exporting $(basename "$P12") (blank if none): " P12_PASSWORD; echo
  if security import "$P12" -k "$KEYCHAIN" -P "$P12_PASSWORD" -T /usr/bin/codesign >/dev/null 2>&1; then
    break
  fi
  echo "That password doesn't open $(basename "$P12")." >&2
  [ "$TRY" = 3 ] && { echo "Giving up. Export the certificate again with a new password and rerun." >&2; exit 1; }
done
IDENTITY="$(security find-identity -v -p codesigning "$KEYCHAIN" \
  | sed -n 's/.*"\(Developer ID Application: .*\)"$/\1/p' | head -n 1)"
[ -n "$IDENTITY" ] || { echo "No valid Developer ID Application identity with a private key in $P12" >&2; exit 1; }
TEAM_ID="$(sed -n 's/.*(\([A-Z0-9]\{10\}\))$/\1/p' <<<"$IDENTITY")"
echo "Certificate: $IDENTITY"

read -rp "Apple ID email: " APPLE_ID
read -rsp "App-specific password: " APPLE_APP_SPECIFIC_PASSWORD; echo

echo "Checking the notarization credentials with Apple..."
xcrun notarytool history --apple-id "$APPLE_ID" --password "$APPLE_APP_SPECIFIC_PASSWORD" \
  --team-id "$TEAM_ID" >/dev/null \
  || { echo "Apple rejected the Apple ID / app-specific password for team $TEAM_ID" >&2; exit 1; }

base64 <"$P12" | tr -d '\n' | gh secret set MAC_CSC_LINK -R "$REPO"
printf '%s' "$P12_PASSWORD" | gh secret set MAC_CSC_KEY_PASSWORD -R "$REPO"
printf '%s' "$APPLE_ID" | gh secret set APPLE_ID -R "$REPO"
printf '%s' "$APPLE_APP_SPECIFIC_PASSWORD" | gh secret set APPLE_APP_SPECIFIC_PASSWORD -R "$REPO"
printf '%s' "$TEAM_ID" | gh secret set APPLE_TEAM_ID -R "$REPO"
echo "Done: the next v* tag on $REPO is signed with \"$IDENTITY\" and notarized."
