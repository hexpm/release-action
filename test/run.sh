#!/usr/bin/env bash

# Runs the release scripts with the fake gh, curl, mix and rebar3 in test/bin.
# The versions are read with the real elixir and erl.
#
#   test/run.sh            runs every test
#   test/run.sh PATTERN    runs the tests whose name contains PATTERN

set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

sha=1111111111111111111111111111111111111111

# Copies the fixture $1 to $work and starts with nothing on Hex or GitHub

setup() {
  work="$tmp/work"
  state="$tmp/state"
  rm -rf "$work" "$state" "$tmp/output"
  cp -R "$root/test/fixtures/$1" "$work"
  mkdir -p "$state/hex" "$state/tags" "$state/releases" "$state/objects"
  touch "$state/calls" "$tmp/output"
  package=release_action_$1
  package=${package%_project}_fixture
}

# Runs release.sh in $work with the VAR=value arguments in its environment, and
# sets $status and $output

run() {
  set +e
  output=$(
    cd "$work" &&
      env -u BUILD_TOOL -u ORGANIZATION -u CHANGELOG -u TAG_PREFIX -u TAG_MESSAGE -u CREATE_TAG -u CREATE_RELEASE -u WAIT -u DRY_RUN \
        -u GITHUB_REF_TYPE -u GITHUB_REF_NAME \
        PATH="$root/test/bin:$PATH" \
        FAKE_STATE="$state" \
        FAKE_PACKAGE="$package-0.1.0" \
        GITHUB_REPOSITORY=hexpm/example \
        GITHUB_SHA=$sha \
        GITHUB_ACTOR=octocat \
        GITHUB_ACTOR_ID=583231 \
        ACTIONS_ID_TOKEN_REQUEST_URL="https://actions.test/token?api-version=2" \
        ACTIONS_ID_TOKEN_REQUEST_TOKEN=request-token \
        FAKE_ENVIRONMENT=release \
        GITHUB_OUTPUT="$tmp/output" \
        RUNNER_TEMP="$tmp" \
        "$@" "$root/release.sh" 2>&1
  )
  status=$?
  set -e
}

flunk() {
  echo "    $1"
  echo "    script output:"
  echo "      ${output//$'\n'/$'\n'      }"
  echo "    calls:"
  sed 's/^/      /' "$state/calls"
  exit 1
}

assert_status() {
  [ "$status" -eq "$1" ] || flunk "expected exit status $1, got $status"
}

assert_output() {
  case "$output" in
    *"$1"*) ;;
    *) flunk "expected the output to contain: $1" ;;
  esac
}

refute_output() {
  case "$output" in
    *"$1"*) flunk "expected the output not to contain: $1" ;;
    *) ;;
  esac
}

assert_result() {
  grep -qxF "$1" "$tmp/output" || flunk "expected the line $1 in GITHUB_OUTPUT, got: $(tr '\n' ' ' < "$tmp/output")"
}

assert_called() {
  grep -qF -- "$1" "$state/calls" || flunk "expected a call containing: $1"
}

refute_called() {
  ! grep -qF -- "$1" "$state/calls" || flunk "expected no call containing: $1"
}

assert_file() {
  [ "$(cat "$1")" = "$2" ] || flunk "expected $1 to be:
$2
    got:
$(cat "$1" 2>&1)"
}

assert_exists() {
  [ -e "$1" ] || flunk "expected $1 to exist"
}

refute_exists() {
  [ ! -e "$1" ] || flunk "expected $1 not to exist"
}

# No publish, tag or release

refute_changes() {
  refute_called "publish"
  refute_called "--method POST"
  refute_called "release create"
}

replace() {
  perl -pi -e "s/\\Q$2\\E/$3/" "$work/$1"
}

existing_tag() {
  touch "$state/tags/$1"
}

existing_release() {
  mkdir "$state/releases/$1"
}

setup_draft() {
  setup mix_project
  git -C "$work" init -q
  echo "# Changelog" > "$work/CHANGELOG.md"
  git -C "$work" add CHANGELOG.md
  before=$(git -C "$work" write-tree)
  cp "$root/test/fixtures/mix_project/CHANGELOG.md" "$work/"
}

run_draft() {
  set +e
  output=$(
    cd "$work" &&
      env PATH="$root/test/bin:$PATH" FAKE_STATE="$state" \
        GITHUB_REPOSITORY=hexpm/example GITHUB_SHA=$sha BEFORE="$before" \
        RUNNER_TEMP="$tmp" "$@" "$root/.github/draft-release.sh" 2>&1
  )
  status=$?
  set -e
}

test_draft_release_from_the_first_changelog_section() {
  setup_draft
  run_draft

  assert_status 0
  assert_called "release create v0.1.0 --repo hexpm/example --draft --title v0.1.0 --target $sha --notes-file"
  assert_file "$state/releases/v0.1.0/notes" "### Enhancements

* Add the first feature

### Bug fixes

* Fix the first bug"
  refute_exists "$state/tags/v0.1.0"

  echo "Edited notes" > "$state/releases/v0.1.0/notes"
  run_draft
  assert_status 0
  assert_file "$state/releases/v0.1.0/notes" "Edited notes"
}

test_draft_skips_existing_tag() {
  setup_draft
  git -C "$work" tag v0.1.0 "$before"
  run_draft

  assert_status 0
  refute_changes
}

test_draft_skips_edits_to_existing_versions() {
  setup_draft
  git -C "$work" add CHANGELOG.md
  before=$(git -C "$work" write-tree)
  echo "* Another change" >> "$work/CHANGELOG.md"
  run_draft

  assert_status 0
  refute_changes
}

test_draft_skips_prereleases() {
  setup_draft
  replace CHANGELOG.md v0.1.0 v0.1.0-rc.1
  run_draft

  assert_status 0
  refute_changes
}

test_draft_rejects_empty_notes() {
  setup_draft
  printf '## v1.2.3\n\n## v1.2.2\n\n* Earlier release\n' > "$work/CHANGELOG.md"
  run_draft

  assert_status 1
  assert_output "The changelog section for v1.2.3 is empty"
  refute_changes
}

test_draft_when_notes_are_added_to_an_empty_section() {
  setup_draft
  printf '## v1.2.3\n\n' > "$work/CHANGELOG.md"
  git -C "$work" add CHANGELOG.md
  before=$(git -C "$work" write-tree)
  echo "* A new feature" >> "$work/CHANGELOG.md"
  run_draft

  assert_status 0
  assert_file "$state/releases/v1.2.3/notes" "* A new feature"
}

test_draft_fails_when_listing_releases_fails() {
  setup_draft
  run_draft FAKE_FAIL=list

  assert_status 1
  refute_changes
}

test_mix_releases_a_new_version() {
  setup mix_project
  run

  assert_status 0
  assert_called "mix deps.get"
  assert_called "mix hex.publish --yes --wait"
  assert_exists "$state/hex/$package-0.1.0"

  assert_file "$state/tags/v0.1.0" "tag=v0.1.0
message=Release v0.1.0
object=$sha
type=commit
tagger=octocat <583231+octocat@users.noreply.github.com>"

  assert_called "release create v0.1.0 --repo hexpm/example --title v0.1.0 --verify-tag --notes-file"
  refute_called "--prerelease"

  assert_file "$state/releases/v0.1.0/notes" "### Enhancements

* Add the first feature

### Bug fixes

* Fix the first bug"

  assert_result version=0.1.0
  assert_result tag=v0.1.0
  assert_result released=true
}

test_rebar3_releases_a_new_version() {
  setup rebar3_project
  run

  assert_status 0
  assert_called "rebar3 hex publish --repo hexpm --yes --wait"
  refute_called "mix"
  assert_exists "$state/hex/$package-0.1.0"
  assert_exists "$state/tags/v0.1.0"
  assert_file "$state/releases/v0.1.0/notes" "- Add the first feature"
  assert_result version=0.1.0
  assert_result released=true
}

test_publishes_before_tagging_and_tags_before_releasing() {
  setup mix_project
  run

  assert_file <(grep -oE 'hex.publish|git/tags|git/refs|release create' "$state/calls") "hex.publish
git/tags
git/refs
release create"
}

test_does_nothing_when_the_version_is_released() {
  setup mix_project
  touch "$state/hex/$package-0.1.0"
  existing_tag v0.1.0
  existing_release v0.1.0
  run

  assert_status 0
  assert_output "Nothing to release"
  refute_changes
  refute_called "deps.get"
  assert_result version=0.1.0
  assert_result tag=v0.1.0
  assert_result released=false
}

test_second_run_does_nothing() {
  setup mix_project
  run
  : > "$state/calls"
  : > "$tmp/output"
  run

  assert_status 0
  refute_changes
  assert_result released=false
}

test_failed_publish_leaves_no_tag_or_release() {
  setup mix_project
  run FAKE_FAIL=publish

  assert_status 1
  refute_called "--method POST"
  refute_called "release create"
}

test_rerun_after_failed_tag_skips_the_publish() {
  setup mix_project
  run FAKE_FAIL=tag-ref

  assert_status 1
  assert_exists "$state/hex/$package-0.1.0"
  refute_exists "$state/tags/v0.1.0"
  refute_called "release create"

  : > "$state/calls"
  run

  assert_status 0
  refute_called "publish"
  assert_exists "$state/tags/v0.1.0"
  assert_exists "$state/releases/v0.1.0"
  assert_result released=true
}

test_rerun_after_failed_release_only_creates_the_release() {
  setup mix_project
  run FAKE_FAIL=release

  assert_status 1
  assert_exists "$state/tags/v0.1.0"

  : > "$state/calls"
  run

  assert_status 0
  refute_called "publish"
  refute_called "--method POST"
  assert_exists "$state/releases/v0.1.0"
  assert_result released=true
}

test_existing_tag_without_hex_release_is_published() {
  setup mix_project
  existing_tag v0.1.0
  run

  assert_status 0
  assert_called "mix hex.publish"
  refute_called "--method POST"
  assert_exists "$state/releases/v0.1.0"
}

test_tag_push_releases_the_tagged_version() {
  setup mix_project
  existing_tag v0.1.0
  run GITHUB_REF_TYPE=tag GITHUB_REF_NAME=v0.1.0

  assert_status 0
  assert_called "mix hex.publish --yes --wait"
  assert_output "The tag v0.1.0 already exists"
  refute_called "--method POST"
  assert_file "$state/releases/v0.1.0/notes" "### Enhancements

* Add the first feature

### Bug fixes

* Fix the first bug"
  assert_result released=true
}

test_tag_push_for_another_version_fails() {
  setup mix_project
  existing_tag v0.2.0
  run GITHUB_REF_TYPE=tag GITHUB_REF_NAME=v0.2.0

  assert_status 1
  assert_output "::error::The workflow runs for the tag v0.2.0, but the version of $package is 0.1.0, whose tag is v0.1.0"
  refute_called "curl"
  refute_changes
}

test_tag_push_with_tag_prefix() {
  setup mix_project
  printf '## fixture-0.1.0\n\n* One\n' > "$work/CHANGELOG.md"
  existing_tag fixture-0.1.0
  run TAG_PREFIX=fixture- GITHUB_REF_TYPE=tag GITHUB_REF_NAME=fixture-0.1.0

  assert_status 0
  assert_called "mix hex.publish"
  assert_exists "$state/releases/fixture-0.1.0/notes"
}

test_tag_push_dry_run_checks_the_tag() {
  setup mix_project
  run DRY_RUN=true GITHUB_REF_TYPE=tag GITHUB_REF_NAME=v0.2.0

  assert_status 1
  assert_output "::error::The workflow runs for the tag v0.2.0"
  refute_called "publish"
}

test_branch_push_ignores_the_ref_name() {
  setup mix_project
  run GITHUB_REF_TYPE=branch GITHUB_REF_NAME=main

  assert_status 0
  assert_exists "$state/tags/v0.1.0"
  assert_exists "$state/releases/v0.1.0"
}

test_publish_only() {
  setup mix_project
  rm "$work/CHANGELOG.md"
  run CREATE_TAG=false CREATE_RELEASE=false

  assert_status 0
  assert_called "mix hex.publish --yes --wait"
  assert_exists "$state/hex/$package-0.1.0"
  refute_called "gh "
  refute_exists "$state/tags/v0.1.0"
  refute_exists "$state/releases/v0.1.0"
  assert_result released=true
}

test_publish_only_does_nothing_when_the_version_is_on_hex() {
  setup mix_project
  touch "$state/hex/$package-0.1.0"
  run CREATE_TAG=false CREATE_RELEASE=false

  assert_status 0
  assert_output "$package 0.1.0 is on Hex. Nothing to release"
  refute_changes
  refute_called "gh "
  assert_result released=false
}

test_publish_only_dry_run() {
  setup mix_project
  run DRY_RUN=true CREATE_TAG=false CREATE_RELEASE=false

  assert_status 0
  assert_called "mix hex.publish --yes --dry-run"
  refute_called "gh "
  case "$output" in
    *"would tag"* | *"would create"*) flunk "expected no tag or release in the dry run" ;;
  esac
}

test_tag_without_github_release() {
  setup mix_project
  rm "$work/CHANGELOG.md"
  run CREATE_RELEASE=false

  assert_status 0
  assert_called "mix hex.publish"
  assert_exists "$state/tags/v0.1.0"
  refute_called "releases/tags"
  refute_called "release create"
  assert_result released=true
}

test_github_release_without_tag_uses_the_existing_tag() {
  setup mix_project
  existing_tag v0.1.0
  run CREATE_TAG=false

  assert_status 0
  assert_called "mix hex.publish"
  refute_called "--method POST"
  refute_output "The tag v0.1.0 already exists"
  assert_exists "$state/releases/v0.1.0/notes"
}

test_github_release_without_tag_fails_before_publishing_when_the_tag_is_missing() {
  setup mix_project
  run CREATE_TAG=false

  assert_status 1
  assert_output "::error::The tag v0.1.0 doesn't exist, and the GitHub release needs it"
  refute_changes
}

test_github_release_without_tag_does_nothing_when_the_version_is_released() {
  setup mix_project
  touch "$state/hex/$package-0.1.0"
  existing_tag v0.1.0
  existing_release v0.1.0
  run CREATE_TAG=false

  assert_status 0
  assert_output "$package 0.1.0 is on Hex, the GitHub release v0.1.0 exists. Nothing to release"
  refute_changes
}

test_fails_when_hex_answers_with_an_error() {
  setup mix_project
  run FAKE_HEX_STATUS=500

  assert_status 1
  assert_output '::error::https://hex.pm/api returned HTTP status "500"'
  refute_changes
}

test_fails_when_hex_is_unreachable() {
  setup mix_project
  run FAKE_HEX_STATUS=000

  assert_status 1
  assert_output "::error::Could not reach https://hex.pm/api"
  refute_changes
}

test_fails_when_github_answers_with_an_error() {
  setup mix_project
  run FAKE_GITHUB_STATUS=403

  assert_status 1
  assert_output '::error::GitHub returned HTTP status "403" when checking for the tag v0.1.0'
  refute_changes
}

test_missing_changelog_section_fails_before_publishing() {
  setup mix_project
  replace mix.exs '@version "0.1.0"' '@version "0.2.0"'
  run

  assert_status 1
  assert_output "::error::CHANGELOG.md has no section with content for 0.2.0"
  refute_changes
}

test_empty_changelog_section_fails_before_publishing() {
  setup mix_project
  printf '# Changelog\n\n## v0.1.0\n\n## v0.0.1\n\n* Initial release\n' > "$work/CHANGELOG.md"
  run

  assert_status 1
  assert_output "::error::CHANGELOG.md has no section with content for 0.1.0"
  refute_changes
}

test_missing_changelog_file_fails_before_publishing() {
  setup mix_project
  rm "$work/CHANGELOG.md"
  run

  assert_status 1
  assert_output "::error::CHANGELOG.md doesn't exist"
  refute_changes
}

test_missing_changelog_is_ignored_when_the_release_exists() {
  setup mix_project
  rm "$work/CHANGELOG.md"
  existing_tag v0.1.0
  existing_release v0.1.0
  run

  assert_status 0
  assert_called "mix hex.publish"
}

test_changelog_path_input() {
  setup mix_project
  mkdir "$work/docs"
  mv "$work/CHANGELOG.md" "$work/docs/changes.md"
  run CHANGELOG=docs/changes.md

  assert_status 0
  assert_exists "$state/releases/v0.1.0/notes"
}

test_empty_changelog_input_generates_the_notes() {
  setup mix_project
  rm "$work/CHANGELOG.md"
  run CHANGELOG=

  assert_status 0
  assert_called "release create v0.1.0 --repo hexpm/example --title v0.1.0 --verify-tag --generate-notes"
  refute_called "--notes-file"
}

changelog_test() {
  setup mix_project
  cat > "$work/CHANGELOG.md"
  run

  assert_status 0
  assert_file "$state/releases/v0.1.0/notes" "$1"
}

test_changelog_heading_without_v() {
  changelog_test "* One" << 'EOF'
## 0.1.0

* One

## 0.0.1

* Zero
EOF
}

test_changelog_heading_in_brackets_with_a_date() {
  changelog_test "### Added

- One" << 'EOF'
# Changelog

## [Unreleased]

## [0.1.0] - 2026-12-10

### Added

- One

## [0.0.1] - 2026-12-01

- Zero

[0.1.0]: https://example.com/compare/v0.0.1...v0.1.0
EOF
}

test_changelog_heading_from_git_ops() {
  changelog_test "### Bug Fixes:

* One" << 'EOF2'
# Change Log

<!-- changelog -->

## [v0.1.0](https://github.com/hexpm/example/compare/v0.0.1...v0.1.0) (2026-12-10)




### Bug Fixes:

* One

## [v0.0.1](https://github.com/hexpm/example/compare/v0.0.0...v0.0.1) (2026-12-01)

* Zero
EOF2
}

test_changelog_section_at_the_end_of_the_file() {
  changelog_test "* One

* Two" << 'EOF'
# Changelog

## v0.2.0-rc.1

* Candidate

## v0.1.0 (2026-12-10)

* One

* Two

EOF
}

test_changelog_ignores_longer_versions_with_the_same_start() {
  changelog_test "* One" << 'EOF'
## v0.1.0-rc.1

* Candidate

## v0.1.01

* Other

## v0.1.0.1

* Other

## v0.1.0

* One
EOF
}

test_changelog_keeps_headings_inside_code_blocks() {
  changelog_test '* One

```elixir
# A comment
## Another comment
```

* Two' << 'EOF'
## v0.1.0

* One

```elixir
# A comment
## Another comment
```

* Two

## v0.0.1
EOF
}

test_changelog_with_top_level_version_headings() {
  changelog_test "## Fixes

* One" << 'EOF'
# v0.1.0

## Fixes

* One

# v0.0.1

* Zero
EOF
}

test_prerelease_version() {
  setup mix_project
  replace mix.exs '@version "0.1.0"' '@version "0.2.0-rc.1"'
  printf '## v0.2.0\n\n* Final\n\n## v0.2.0-rc.1\n\n* Candidate\n\n## v0.1.0\n\n* One\n' > "$work/CHANGELOG.md"
  run FAKE_PACKAGE="$package-0.2.0-rc.1"

  assert_status 0
  assert_exists "$state/tags/v0.2.0-rc.1"
  assert_called "release create v0.2.0-rc.1 --repo hexpm/example --title v0.2.0-rc.1 --verify-tag --notes-file"
  assert_called "--prerelease"
  assert_file "$state/releases/v0.2.0-rc.1/notes" "* Candidate"
  assert_result version=0.2.0-rc.1
}

test_tag_prefix_and_message_inputs() {
  setup mix_project
  printf '## fixture-0.1.0\n\n* One\n' > "$work/CHANGELOG.md"
  run TAG_PREFIX=fixture- "TAG_MESSAGE=Version {version} as {tag}"

  assert_status 0
  assert_file <(sed -n 1,2p "$state/tags/fixture-0.1.0") "tag=fixture-0.1.0
message=Version 0.1.0 as fixture-0.1.0"
  assert_file "$state/releases/fixture-0.1.0/notes" "* One"
  assert_result tag=fixture-0.1.0
}

test_empty_tag_prefix() {
  setup mix_project
  run TAG_PREFIX=

  assert_status 0
  assert_exists "$state/tags/0.1.0"
  assert_exists "$state/releases/0.1.0/notes"
  assert_result tag=0.1.0
}

test_wait_input_false_publishes_without_wait() {
  setup mix_project
  run WAIT=false

  assert_status 0
  assert_called "mix hex.publish --yes"
  refute_called "--wait"
  assert_exists "$state/tags/v0.1.0"
  assert_exists "$state/releases/v0.1.0"
}

test_rebar3_wait_input_false() {
  setup rebar3_project
  run WAIT=false

  assert_status 0
  assert_called "rebar3 hex publish --repo hexpm --yes"
  refute_called "--wait"
}

test_dry_run_creates_nothing() {
  setup mix_project
  run DRY_RUN=true

  assert_status 0
  assert_called "mix hex.publish --yes --dry-run"
  refute_called "--wait"
  refute_called "--method POST"
  refute_called "release create"
  refute_exists "$state/hex/$package-0.1.0"
  assert_output "Dry run: would tag $sha as v0.1.0"
  assert_output "Dry run: would create the GitHub release v0.1.0"
  assert_result version=0.1.0
  assert_result released=false
}

test_rebar3_dry_run() {
  setup rebar3_project
  run DRY_RUN=true

  assert_status 0
  assert_called "rebar3 hex publish --repo hexpm --yes --dry-run"
  refute_exists "$state/hex/$package-0.1.0"
}

test_dry_run_checks_the_changelog() {
  setup mix_project
  rm "$work/CHANGELOG.md"
  run DRY_RUN=true

  assert_status 1
  refute_called "publish"
}

test_mix_package_name() {
  setup mix_project
  replace mix.exs 'package: [' 'package: [name: "other_name",'
  run FAKE_PACKAGE=other_name-0.1.0

  assert_status 0
  assert_called "https://hex.pm/api/packages/other_name/releases/0.1.0"
  assert_exists "$state/hex/other_name-0.1.0"
}

test_mix_organization_package() {
  setup mix_project
  mkdir "$state/hex/acme"
  replace mix.exs 'package: [' 'package: [organization: "acme",'
  run FAKE_PACKAGE="acme/$package-0.1.0"

  assert_status 0
  assert_called "audience=hexpm"
  assert_called "scope=repository:acme"
  assert_called "https://repo.hex.pm/repos/acme/tarballs/$package-0.1.0.tar"
  refute_called "https://hex.pm/api/packages"
  assert_called "mix hex.publish --yes --wait"
  assert_exists "$state/hex/acme/$package-0.1.0"
  assert_exists "$state/releases/v0.1.0"
  assert_output "::add-mask::fake-hex-token"
  assert_result released=true
}

test_organization_package_that_is_released() {
  setup rebar3_project
  mkdir "$state/hex/acme"
  touch "$state/hex/acme/$package-0.1.0"
  existing_tag v0.1.0
  existing_release v0.1.0
  run ORGANIZATION=acme

  assert_status 0
  refute_changes
  assert_result released=false
}

test_rebar3_organization_input() {
  setup rebar3_project
  mkdir "$state/hex/acme"
  run ORGANIZATION=acme FAKE_PACKAGE="acme/$package-0.1.0"

  assert_status 0
  assert_called "scope=repository:acme"
  assert_called "rebar3 hex publish --repo hexpm:acme --yes --wait"
  assert_exists "$state/hex/acme/$package-0.1.0"
}

test_organization_input_is_ignored_for_mix() {
  setup mix_project
  run ORGANIZATION=acme

  assert_status 0
  assert_called "https://hex.pm/api/packages/$package/releases/0.1.0"
  refute_called "repo.hex.pm"
  assert_called "mix hex.publish --yes --wait"
  assert_exists "$state/hex/$package-0.1.0"
}

test_organization_dry_run() {
  setup rebar3_project
  run ORGANIZATION=acme DRY_RUN=true

  assert_status 0
  assert_called "scope=repository:acme"
  assert_called "rebar3 hex publish --repo hexpm:acme --yes --dry-run"
  refute_called "audience=release-action"
}

test_organization_without_workload_identity_fails() {
  setup rebar3_project
  run ORGANIZATION=acme FAKE_FAIL=exchange

  assert_status 1
  assert_output "::error::Hex gave no token that fetches from the organization acme"
  assert_output "no matching workload identity"
  refute_changes
}

test_organization_repository_that_denies_the_token_fails() {
  setup rebar3_project
  run ORGANIZATION=acme FAKE_HEX_STATUS=403

  assert_status 1
  assert_output '::error::https://repo.hex.pm returned HTTP status "403"'
  refute_changes
}

test_invalid_organization_is_rejected() {
  setup rebar3_project
  run ORGANIZATION=acme/other

  assert_status 1
  assert_output '::error::The organization "acme/other" isn'
  refute_called "curl"
}

test_job_without_environment_fails() {
  setup mix_project
  run FAKE_ENVIRONMENT=

  assert_status 1
  assert_output "::error::The job has no GitHub environment"
  assert_called "audience=release-action"
  refute_called "hex.pm"
  refute_changes
}

test_job_without_environment_fails_when_the_version_is_released() {
  setup mix_project
  touch "$state/hex/$package-0.1.0"
  existing_tag v0.1.0
  existing_release v0.1.0
  run FAKE_ENVIRONMENT=

  assert_status 1
  assert_output "::error::The job has no GitHub environment"
}

test_job_without_id_token_permission_fails() {
  setup mix_project
  run ACTIONS_ID_TOKEN_REQUEST_URL=

  assert_status 1
  assert_output '::error::The job can'"'"'t request an OIDC token, add "id-token: write"'
  refute_called "curl"
  refute_changes
}

test_failed_oidc_token_request_fails() {
  setup mix_project
  run FAKE_FAIL=oidc

  assert_status 1
  assert_output "::error::Could not read the job's OIDC token"
  refute_changes
}

test_dry_run_needs_no_environment_or_id_token() {
  setup mix_project
  run DRY_RUN=true FAKE_ENVIRONMENT= ACTIONS_ID_TOKEN_REQUEST_URL=

  assert_status 0
  assert_called "mix hex.publish --yes --dry-run"
}

test_mix_version_that_is_not_a_hex_version_is_rejected() {
  setup mix_project
  replace mix.exs '@version "0.1.0"' '@version "0.1"'
  run

  assert_status 1
  assert_output '::error::The version "0.1" of release_action_mix_fixture isn'
  refute_called "curl"
}

test_rebar3_pkg_name() {
  setup rebar3_project
  replace src/release_action_rebar3_fixture.app.src '{registered, []}' '{pkg_name, other_name}'
  run FAKE_PACKAGE=other_name-0.1.0

  assert_status 0
  assert_called "https://hex.pm/api/packages/other_name/releases/0.1.0"
}

test_rebar3_git_vsn_is_rejected() {
  setup rebar3_project
  replace src/release_action_rebar3_fixture.app.src '{vsn, "0.1.0"}' '{vsn, git}'
  run

  assert_status 1
  assert_output "::error::src/release_action_rebar3_fixture.app.src has {vsn, git}. The action needs a version string"
  refute_called "curl"
  refute_changes
}

test_rebar3_semver_vsn_is_rejected() {
  setup rebar3_project
  replace src/release_action_rebar3_fixture.app.src '{vsn, "0.1.0"}' '{vsn, {git, short}}'
  run

  assert_status 1
  assert_output "has {vsn, {git,short}}"
}

test_rebar3_app_src_script_is_rejected() {
  setup rebar3_project
  touch "$work/src/release_action_rebar3_fixture.app.src.script"
  run

  assert_status 1
  assert_output "::error::src/release_action_rebar3_fixture.app.src.script can change the version"
}

test_rebar3_without_app_src_is_rejected() {
  setup rebar3_project
  rm "$work/src/release_action_rebar3_fixture.app.src"
  run

  assert_status 1
  assert_output "::error::Found no src/*.app.src file"
}

test_rebar3_with_several_app_src_is_rejected() {
  setup rebar3_project
  cp "$work/src/release_action_rebar3_fixture.app.src" "$work/src/other.app.src"
  run

  assert_status 1
  assert_output "::error::Found more than one .app.src file"
}

test_both_build_tools_need_the_input() {
  setup mix_project
  touch "$work/rebar.config"
  run

  assert_status 1
  assert_output "::error::Found both mix.exs and rebar.config"
}

test_build_tool_input_overrides_detection() {
  setup mix_project
  touch "$work/rebar.config"
  run BUILD_TOOL=mix

  assert_status 0
  assert_called "mix hex.publish"
  refute_called "rebar3"
}

test_build_tool_input_rebar3() {
  setup rebar3_project
  touch "$work/mix.exs"
  run BUILD_TOOL=rebar3

  assert_status 0
  assert_called "rebar3 hex publish"
  refute_called "mix"
}

test_unknown_build_tool_input_is_rejected() {
  setup mix_project
  run BUILD_TOOL=gleam

  assert_status 1
  assert_output '::error::The build-tool input is "gleam"'
}

test_no_build_tool_file_is_rejected() {
  setup mix_project
  rm "$work/mix.exs"
  run

  assert_status 1
  assert_output "::error::Found neither mix.exs nor rebar.config"
}

failed=0
count=0

for name in $(declare -F | awk '{ print $3 }' | grep '^test_' | grep -- "${1:-}"); do
  count=$((count + 1))

  set +e
  (
    set -e
    "$name"
  )
  result=$?
  set -e

  if [ "$result" -eq 0 ]; then
    echo "ok    $name"
  else
    echo "FAIL  $name"
    failed=$((failed + 1))
  fi
done

echo
echo "$count tests, $failed failures"
[ "$count" -gt 0 ] && [ "$failed" -eq 0 ]
