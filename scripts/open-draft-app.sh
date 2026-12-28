#!/bin/bash
# open-draft-app.sh <run id>: downloads the app a draft's build kept and opens
# it, beside the installed app and Dev. Only builds of this repo's own
# branches: a pull request from a fork can upload an app under the same name.

set -euo pipefail

RUN="${1:?usage: open-draft-app.sh <run id>}"
REPO="SeanSmithWorks/ghostties"

FROM="$(gh api "repos/${REPO}/actions/runs/${RUN}" --jq .head_repository.full_name)"
if [ "$(tr '[:upper:]' '[:lower:]' <<< "$FROM")" != "$(tr '[:upper:]' '[:lower:]' <<< "$REPO")" ]; then
    echo "error: run ${RUN} built ${FROM}, not ${REPO}" >&2
    exit 1
fi

DIR="$(mktemp -d)"
gh run download "$RUN" -R "$REPO" -n ghostties-draft-app -D "$DIR"
ditto -xk "$DIR/Ghostties Draft.zip" "$DIR"
rm "$DIR/Ghostties Draft.zip"
env -u GHOSTTIES_SESSION_ID -u GHOSTTIES_LAUNCHER open "$DIR/Ghostties Draft.app"
echo "It is in ${DIR}; delete that when you are done."
