#!/bin/bash

set -euo pipefail

TIMESTAMP=$(date +"%Y%m%d-%H%M%S")
HOST="deploy@23.187.248.117"
ROOT="/var/www/site"

echo "Building site..."
npm run build

# A failed or empty build must never reach rsync: --delete below would happily
# publish the emptiness and take the live site down with it.
[ -s dist/index.html ] || { echo "✗ Build produced no dist/index.html — aborting."; exit 1; }

echo "Committing changes..."
git add -A

# Message can come in as `npm run deploy -- "my message"`; otherwise ask.
COMMIT_MSG="${1:-}"
if [ -z "$COMMIT_MSG" ]; then
    read -p "📝 Enter commit message: " COMMIT_MSG
fi

git commit -m "$COMMIT_MSG" || echo "No changes to commit"

# Publishing comes BEFORE the push. GitHub is where the source is backed up, not
# where the site is served from, so an outage or a rejected push there is no
# reason for the site to go un-updated -- which is exactly what used to happen:
# `set -e` killed the script at `git push` and the upload never ran.

echo "Creating release folder..."
# Reuse the previous release as a baseline so only changed files upload
# (each release is a fresh empty dir, so without this rsync re-sends everything).
PREV=$(ssh "$HOST" "readlink -f $ROOT/current" 2>/dev/null || true)
ssh "$HOST" "mkdir -p $ROOT/releases/$TIMESTAMP"

echo "Uploading files..."
# --checksum: Vite rewrites every file with a fresh mtime each build, so compare by
#   content, not timestamp. --link-dest hard-links unchanged files from the previous
#   release (instant, ~no extra disk); only changed files actually transfer.
rsync -az --checksum --delete \
  ${PREV:+--link-dest="$PREV"} \
  dist/ \
  "$HOST:$ROOT/releases/$TIMESTAMP/"

echo "Switching live site..."
ssh "$HOST" "ln -sfn $ROOT/releases/$TIMESTAMP $ROOT/current"

echo "✓ Site is live: https://laurenshutt.dev"

# Now back the source up to GitHub. -c http.postBuffer raises the 1MiB default that
# makes HTTPS pushes carrying a binary of any size die with "RPC failed; HTTP 400".
# Never fatal: the site is already published by this point, and a push that fails
# here is recoverable by hand, so say so loudly rather than exiting non-zero.
echo "Pushing to GitHub..."
if git -c http.postBuffer=524288000 push origin main; then
    echo "✓ Pushed to GitHub."
else
    echo
    echo "⚠️  GitHub push FAILED — but the site IS live."
    echo "   Your commit is local only. Retry with:"
    echo "       git -c http.postBuffer=524288000 push origin main"
fi

echo "Deployment complete!"
