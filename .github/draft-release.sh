#!/usr/bin/env bash

set -euo pipefail

# Print the version of the first section and write its notes to $1.
first_section() {
  : > "$1"
  awk -v notes="$1" '
    /^(```|~~~)/ { fenced = !fenced }
    !fenced && /^## / && !section { print $2; section = 1; next }
    !fenced && /^##? / && section { exit }
    section && /^[ \t]*$/ { if (started) blank++; next }
    section {
      for (; blank > 0; blank--) print "" > notes
      print > notes
      started = 1
    }
  '
}

notes="$RUNNER_TEMP/notes.md"
tag=$(first_section "$notes" < CHANGELOG.md)
if [[ ! "$tag" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "The first changelog section doesn't name a stable version"
  exit 0
fi

if [ ! -s "$notes" ]; then
  echo "::error::The changelog section for $tag is empty"
  exit 1
fi

git show "$BEFORE:CHANGELOG.md" > "$RUNNER_TEMP/previous-changelog.md"
previous=$(first_section "$RUNNER_TEMP/previous.md" < "$RUNNER_TEMP/previous-changelog.md")
if [ "$tag" = "$previous" ] && [ -s "$RUNNER_TEMP/previous.md" ]; then
  echo "$tag was already in the changelog"
  exit 0
fi

# The list includes drafts, which don't need a tag yet.
releases=$(gh api --paginate "repos/$GITHUB_REPOSITORY/releases" --jq '.[].tag_name')
if grep -Fxq "$tag" <<< "$releases" || git show-ref --verify --quiet "refs/tags/$tag"; then
  echo "The release or tag $tag already exists"
  exit 0
fi

gh release create "$tag" --repo "$GITHUB_REPOSITORY" --draft --title "$tag" \
  --target "$GITHUB_SHA" --notes-file "$notes"
