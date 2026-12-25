#!/usr/bin/env bash
# Run once to create the billed Basic account. After Microsoft verifies the
# organization, run again with the approved identity validation ID.
set -euo pipefail

fail() { echo "$*" >&2; exit 1; }
case "${1:-}" in
  --create-basic|--connect) [[ $# == 1 ]] || fail "No additional arguments expected" ;;
  --configure) [[ $# == 2 && -n "$2" ]] || fail "Supply the approved identity validation ID" ;;
  *) fail "Usage: $0 --create-basic | --connect | --configure VALIDATION_ID" ;;
esac
export AZURE_CORE_ONLY_SHOW_ERRORS=true
az account get-access-token --output none || fail "Sign in with az login first."
subscription=$(az account show --query id -o tsv)
tenant=$(az account show --query tenantId -o tsv)
repo=$(gh repo view --json nameWithOwner --jq .nameWithOwner)
[[ "$repo" == darasus/moviestream ]] || fail "Expected the MovieStream repository"
prefix=$(gh api "repos/$repo/actions/oidc/customization/sub" --jq 'select(.use_default) | .sub_claim_prefix')
[[ "$prefix" == repo:darasus@*/moviestream@* ]] || fail "Review the repository OIDC subject before continuing."
group=rg-moviestream-signing
account="moviestream-${subscription:0:8}"
profile=moviestream-windows
identity=moviestream-release
region=northeurope
az extension show -n artifact-signing -o none 2>/dev/null || az extension add -n artifact-signing

if [[ "$1" == --create-basic ]]; then
  for provider in Microsoft.CodeSigning Microsoft.ManagedIdentity; do
    if [[ $(az provider show -n "$provider" --query registrationState -o tsv) != Registered ]]; then
      az provider register -n "$provider" --wait
    fi
  done
  accounts=$(az artifact-signing list -o json)
  if [[ $(jq length <<<"$accounts") == 0 ]]; then
    az group create -n "$group" -l "$region" -o none
    az artifact-signing create -g "$group" -n "$account" -l "$region" --sku Basic -o none
  elif ! jq -e --arg name "$account" 'any(.[]; .name == $name)' <<<"$accounts" >/dev/null; then
    fail "Existing signing account found. Review it before creating another paid account."
  fi
fi

resource=$(az artifact-signing show -g "$group" -n "$account" -o json)
jq -e --arg region "$region" '.location == $region and .provisioningState == "Succeeded"' <<<"$resource" >/dev/null ||
  fail "Expected a provisioned North Europe account."
scope=$(jq -er .id <<<"$resource")
if [[ "$1" == --create-basic ]]; then
  user=$(az ad signed-in-user show --query id -o tsv)
  az role assignment create --role "Artifact Signing Identity Verifier" --scope "$scope" \
    --assignee-object-id "$user" --assignee-principal-type User -o none
  echo "Submit a Public Trust organization validation in the Azure portal."
  echo "https://portal.azure.com/#resource$scope"
  exit 0
fi

if [[ "$1" == --configure ]]; then
  profiles=$(az artifact-signing certificate-profile list -g "$group" --account-name "$account" -o json)
  if ! jq -e --arg name "$profile" 'any(.[]; .name == $name)' <<<"$profiles" >/dev/null; then
    az artifact-signing certificate-profile create -g "$group" --account-name "$account" \
      -n "$profile" --profile-type PublicTrust --identity-validation-id "$2" -o none
  fi
  certificate=$(az artifact-signing certificate-profile show -g "$group" --account-name "$account" -n "$profile" -o json)
  jq -e --arg id "$2" '.profileType == "PublicTrust" and .identityValidationId == $id and .status == "Active"' \
    <<<"$certificate" >/dev/null || fail "The requested public trust profile isn't active."
  profileScope=$(jq -er .id <<<"$certificate")
fi

# Keep the release identity dedicated to this repository and branch.
identities=$(az identity list -g "$group" -o json)
if ! jq -e --arg name "$identity" 'any(.[]; .name == $name)' <<<"$identities" >/dev/null; then
  az identity create -g "$group" -n "$identity" -l "$region" -o none
fi
principal=$(az identity show -g "$group" -n "$identity" -o json)
subject="$prefix:ref:refs/heads/main"
issuer=https://token.actions.githubusercontent.com
audience=api://AzureADTokenExchange
credentials=$(az identity federated-credential list -g "$group" --identity-name "$identity" -o json)
if [[ $(jq length <<<"$credentials") == 0 ]]; then
  az identity federated-credential create -g "$group" --identity-name "$identity" -n github-main \
    --issuer "$issuer" --subject "$subject" --audiences "$audience" -o none
elif ! jq -e --arg sub "$subject" --arg iss "$issuer" --arg aud "$audience" \
    'length == 1 and .[0].subject == $sub and .[0].issuer == $iss and .[0].audiences == [$aud]' \
    <<<"$credentials" >/dev/null; then
  fail "Unexpected federated credentials on the release identity."
fi
if [[ "$1" == --configure ]]; then
  az role assignment create --role "Artifact Signing Certificate Profile Signer" --scope "$profileScope" \
    --assignee-object-id "$(jq -er .principalId <<<"$principal")" --assignee-principal-type ServicePrincipal -o none
fi

gh variable set WINDOWS_SIGNING_CLIENT_ID -R "$repo" --body "$(jq -er .clientId <<<"$principal")"
gh variable set WINDOWS_SIGNING_TENANT_ID -R "$repo" --body "$tenant"
gh variable set WINDOWS_SIGNING_SUBSCRIPTION_ID -R "$repo" --body "$subscription"
gh variable set WINDOWS_SIGNING_ACCOUNT -R "$repo" --body "$account"
if [[ "$1" == --connect ]]; then
  echo "GitHub trust configured. Run --configure after Microsoft approves the organization."
  exit 0
fi
gh variable set WINDOWS_SIGNING_PROFILE -R "$repo" --body "$profile"
echo "The GitHub release identity is configured for $profile."
