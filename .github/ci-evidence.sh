#!/usr/bin/env bash
# Keeps the evidence of a failed CI job without GitHub Actions storage (owner decision: CI uses only GitHub services
# that are free without limit). Zips the given paths and uploads them as <run id>-<attempt>-<name>.zip to the rolling
# prerelease "ci-evidence" (created when missing), then deletes that release's assets older than 14 days.
# Usage: .github/ci-evidence.sh <name> <path>...   Needs GH_TOKEN with contents: write (read-only on fork PRs: the
# calling step is continue-on-error, so a refused upload never fails the job).
set -euo pipefail
name="$1"; shift
tag=ci-evidence
repo="$GITHUB_REPOSITORY"
asset="${GITHUB_RUN_ID}-${GITHUB_RUN_ATTEMPT}-${name}.zip"

paths=()
for p in "$@"; do [ -e "$p" ] && paths+=("$p"); done
if [ "${#paths[@]}" -eq 0 ]; then echo "No evidence files for $name."; exit 0; fi
python3 -m zipfile -c "$RUNNER_TEMP/$asset" "${paths[@]}"

# gh CLI: preinstalled on GitHub-hosted runners; otherwise a pinned, checksum-verified copy.
if ! command -v gh > /dev/null; then
  v=2.108.0
  curl -fsSL -o "$RUNNER_TEMP/gh.tgz" "https://github.com/cli/cli/releases/download/v$v/gh_${v}_linux_amd64.tar.gz"
  echo "09e70fd99387e52be0194131aafbac111d3404970ccc0a936f77654bba5f691e  $RUNNER_TEMP/gh.tgz" | sha256sum -c -
  tar -xzf "$RUNNER_TEMP/gh.tgz" -C "$RUNNER_TEMP"
  PATH="$RUNNER_TEMP/gh_${v}_linux_amd64/bin:$PATH"
fi

if ! gh release view "$tag" -R "$repo" > /dev/null 2>&1; then
  # A parallel job may create it first; the second view then succeeds.
  gh release create "$tag" -R "$repo" --prerelease --title "CI evidence (failed runs, 14 days)" \
    --notes "Evidence of failed CI jobs (Playwright reports, traces, visual diffs), one zip per job and run attempt. Assets older than 14 days are deleted by the next failed run. Not a product release." \
    --target "$GITHUB_SHA" \
    || gh release create "$tag" -R "$repo" --prerelease --title "CI evidence (failed runs, 14 days)" \
      --notes "Evidence of failed CI jobs, one zip per job and run attempt. Assets older than 14 days are deleted by the next failed run. Not a product release." \
    || gh release view "$tag" -R "$repo" > /dev/null
fi
gh release upload "$tag" "$RUNNER_TEMP/$asset" -R "$repo" --clobber
echo "Evidence of $name: https://github.com/$repo/releases/download/$tag/$asset" | tee -a "$GITHUB_STEP_SUMMARY"

cutoff="$(date -u -d '14 days ago' +%Y-%m-%dT%H:%M:%SZ)"
release_id="$(gh api "repos/$repo/releases/tags/$tag" --jq .id)"
gh api --paginate "repos/$repo/releases/$release_id/assets?per_page=100" --jq ".[] | select(.created_at < \"$cutoff\") | .id" \
  | while read -r id; do gh api -X DELETE "repos/$repo/releases/assets/$id" && echo "Deleted old evidence asset $id."; done
