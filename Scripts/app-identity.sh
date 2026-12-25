#!/bin/bash
# Read the literal shared settings without evaluating configuration as shell code.
MHE_IDENTITY_CONFIG="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/Config/AppIdentity.xcconfig"
mhe_setting() {
  awk -v key="$1" '$1 == key && $2 == "=" { sub(/^[^=]*=[[:space:]]*/, ""); sub(/[[:space:]]*$/, ""); print; exit }' "$MHE_IDENTITY_CONFIG"
}
APP_NAME="$(mhe_setting MHE_APP_NAME)"
BUNDLE_ID="$(mhe_setting MHE_BUNDLE_IDENTIFIER)"
DEV_BUNDLE_ID="$BUNDLE_ID.dev"
REPO="$(mhe_setting MHE_REPOSITORY)"
DEVELOPER_NAME="$(mhe_setting MHE_DEVELOPER_NAME)"
