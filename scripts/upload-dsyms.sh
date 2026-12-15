#!/usr/bin/env bash
# Xcode build phase of the app target: uploads the dSYMs of a Release build to
# Sentry, so crash reports show function names and lines. Does nothing unless
# the Sentry CLI is installed and SENTRY_ORG and SENTRY_PROJECT are set in
# Config/Local.xcconfig, so builds from source and CI never upload. The CLI
# authenticates with SENTRY_AUTH_TOKEN or the token its login saved.
# A failed upload is a warning, not a build failure.
#
# Sentry CLI 4 is `sentry` (Homebrew: getsentry/tools/sentry); version 3 is
# `sentry-cli`. Version 4 waits for Sentry to process the upload when it runs
# in CI, and --no-wait keeps the archive from waiting on that, as version 3 did.
set -uo pipefail

[ "${CONFIGURATION:-}" = "Release" ] || exit 0
export PATH="$PATH:/opt/homebrew/bin:/usr/local/bin"
if command -v sentry >/dev/null; then
  upload=(sentry debug-files upload --no-wait)
elif command -v sentry-cli >/dev/null; then
  upload=(sentry-cli debug-files upload)
else
  upload=()
fi
if [ ${#upload[@]} -eq 0 ] || [ -z "${SENTRY_ORG:-}" ] || [ -z "${SENTRY_PROJECT:-}" ]; then
  echo "Sentry dSYM upload skipped: needs the Sentry CLI (sentry or sentry-cli), SENTRY_ORG and SENTRY_PROJECT"
  exit 0
fi
if ! "${upload[@]}" "$DWARF_DSYM_FOLDER_PATH"; then
  echo "warning: uploading dSYMs to Sentry failed, so crash reports from this build may not be symbolicated"
fi
