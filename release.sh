#!/usr/bin/env bash

# Releases the Hex package in the current directory when its version isn't
# released yet: publishes it to Hex, tags the commit and creates the GitHub
# release. Each step is skipped when its result already exists, and tagging
# and the GitHub release when CREATE_TAG or CREATE_RELEASE isn't true.
#
# Reads BUILD_TOOL, ORGANIZATION, CHANGELOG, TAG_PREFIX, TAG_MESSAGE,
# CREATE_TAG, CREATE_RELEASE, WAIT and DRY_RUN, and the GITHUB_* ,
# ACTIONS_ID_TOKEN_REQUEST_* and RUNNER_TEMP variables that GitHub Actions
# sets. gh reads its token from GH_TOKEN.

set -euo pipefail

BUILD_TOOL=${BUILD_TOOL:-}
CHANGELOG=${CHANGELOG-CHANGELOG.md}
TAG_PREFIX=${TAG_PREFIX-v}
TAG_MESSAGE=${TAG_MESSAGE:-}
CREATE_TAG=${CREATE_TAG:-true}
CREATE_RELEASE=${CREATE_RELEASE:-true}
WAIT=${WAIT:-true}
DRY_RUN=${DRY_RUN:-false}
HEX_API_URL=https://hex.pm/api
HEX_REPO_URL=https://repo.hex.pm
GITHUB_OUTPUT=${GITHUB_OUTPUT:-/dev/null}

fail() {
  echo "::error::$1"
  exit 1
}

require_oidc() {
  [ -n "${ACTIONS_ID_TOKEN_REQUEST_URL:-}" ] ||
    fail "The job can't request an OIDC token, add \"id-token: write\" to its permissions"
}

# Prints an OIDC token of the job for the audience $1

oidc_token() {
  curl --silent --show-error --fail --retry 3 \
    --header "Authorization: Bearer $ACTIONS_ID_TOKEN_REQUEST_TOKEN" \
    "$ACTIONS_ID_TOKEN_REQUEST_URL&audience=$1" | jq --raw-output .value
}

# Prints the GitHub environment of the job, which is a claim of its OIDC
# token, or nothing when the job has no environment. The token is requested
# for an audience that no service accepts.

job_environment() {
  local token payload
  token=$(oidc_token release-action) || return 1
  payload=$(cut -d . -f 2 <<< "$token" | tr '_-' '/+')

  while [ $((${#payload} % 4)) -ne 0 ]; do
    payload+="="
  done

  base64 -d <<< "$payload" | jq --raw-output '.environment // ""'
}

# Sets $build_tool

detect_build_tool() {
  case "$BUILD_TOOL" in
    mix | rebar3)
      build_tool=$BUILD_TOOL
      ;;
    "")
      if [ -e mix.exs ] && [ -e rebar.config ]; then
        fail "Found both mix.exs and rebar.config, set the build-tool input to mix or rebar3"
      elif [ -e mix.exs ]; then
        build_tool=mix
      elif [ -e rebar.config ]; then
        build_tool=rebar3
      else
        fail "Found neither mix.exs nor rebar.config in $PWD"
      fi
      ;;
    *)
      fail "The build-tool input is \"$BUILD_TOOL\", expected mix or rebar3"
      ;;
  esac
}

# Writes name= and version= lines to $PROJECT_FILE, and for Mix organization=

read_mix_project() {
  elixir -e '
    Mix.start()
    Code.require_file("mix.exs")
    config = Mix.Project.config()
    package = config[:package] || []

    File.write!(System.fetch_env!("PROJECT_FILE"), """
    name=#{package[:name] || config[:app]}
    version=#{config[:version]}
    organization=#{package[:organization]}
    """)
  '
}

read_rebar3_project() {
  erl -noshell -eval '
    Fail = fun(Format, Args) ->
        io:format("::error::" ++ Format ++ "~n", Args),
        halt(1)
    end,
    File =
        case filelib:wildcard("src/*.app.src") of
            [Found] -> Found;
            [] -> Fail("Found no src/*.app.src file", []);
            Many -> Fail("Found more than one .app.src file: ~s", [lists:join(", ", Many)])
        end,
    filelib:is_file(File ++ ".script") andalso
        Fail("~s.script can change the version, which the action reads from ~s only", [File, File]),
    {App, Props} =
        case file:consult(File) of
            {ok, [{application, App0, Props0}]} -> {App0, Props0};
            Other -> Fail("Could not read ~s: ~p", [File, Other])
        end,
    Vsn =
        case proplists:get_value(vsn, Props) of
            String when is_list(String) ->
                String;
            Derived ->
                Fail(
                    "~s has {vsn, ~p}. The action needs a version string such as {vsn, \"1.0.0\"}, "
                    "because a version derived from git comes from the tag the action creates",
                    [File, Derived]
                )
        end,
    Name = proplists:get_value(pkg_name, Props, App),
    ok = file:write_file(
        os:getenv("PROJECT_FILE"),
        io_lib:format("name=~s~nversion=~s~n", [Name, Vsn])
    ),
    halt().
  '
}

project_field() {
  sed -n "s/^$1=//p" "$PROJECT_FILE"
}

# Prints the HTTP status of a GET to the GitHub API

github_status() {
  { gh api --include "$1" 2> /dev/null || true; } | awk 'NR == 1 { print $2 }'
}

# Sets the variable named $1 to true or false for the HTTP status $2, and
# fails for a status that is neither 200 nor 404

exists() {
  case "$2" in
    200) printf -v "$1" true ;;
    404) printf -v "$1" false ;;
    *) fail "$3 returned HTTP status \"$2\" when checking for $4" ;;
  esac
}

# Sets $hex_status to the HTTP status of the release on hex.pm

check_public_package() {
  hex_source=$HEX_API_URL

  hex_status=$(
    curl --silent --show-error --retry 3 --output /dev/null --write-out '%{http_code}' \
      --user-agent hexpm-release-action "$HEX_API_URL/packages/$name/releases/$version"
  ) || fail "Could not reach $HEX_API_URL"
}

# Sets $hex_status to the HTTP status of the release's tarball in the
# organization's repository. The Hex API doesn't answer a workload identity
# about a release, so this exchanges the job's OIDC token for a token that
# fetches from the repository, the way the Hex clients fetch private packages.

check_organization_package() {
  local oidc response token
  hex_source=$HEX_REPO_URL

  require_oidc

  oidc=$(oidc_token hexpm) || fail "Could not get an OIDC token from GitHub"

  response=$(
    curl --silent --show-error --fail-with-body --request POST \
      --user-agent hexpm-release-action \
      --data-urlencode "grant_type=urn:ietf:params:oauth:grant-type:jwt-bearer" \
      --data-urlencode "assertion=$oidc" \
      --data-urlencode "scope=repository:$organization" \
      "$HEX_API_URL/oauth/token"
  ) || fail "Hex gave no token that fetches from the organization $organization: $response"

  token=$(jq --raw-output .access_token <<< "$response")
  echo "::add-mask::$token"

  hex_status=$(
    curl --silent --show-error --retry 3 --head --output /dev/null --write-out '%{http_code}' \
      --user-agent hexpm-release-action --header "Authorization: Bearer $token" \
      "$HEX_REPO_URL/repos/$organization/tarballs/$name-$version.tar"
  ) || fail "Could not reach $HEX_REPO_URL"
}

# Prints the section of $CHANGELOG under the heading that names the version, up
# to the next heading of the same or a higher level, without leading and
# trailing blank lines

changelog_section() {
  awk -v version="$version" -v tag="$tag" '
    function level(line) {
      return match(line, /^#+[ \t]/) ? RLENGTH - 1 : 0
    }

    function names_version(line,    title, rest) {
      title = line
      sub(/^#+[ \t]+/, "", title)
      sub(/^\[/, "", title)

      if (index(title, version) == 1) rest = substr(title, length(version) + 1)
      else if (index(title, "v" version) == 1) rest = substr(title, length(version) + 2)
      else if (index(title, tag) == 1) rest = substr(title, length(tag) + 1)
      else return 0

      return substr(rest, 1, 1) !~ /[0-9A-Za-z.+-]/
    }

    /^(```|~~~)/ { fenced = !fenced }

    {
      heading = fenced ? 0 : level($0)

      if (heading && found && heading <= found) exit

      if (heading && !found) {
        if (names_version($0)) found = heading
        next
      }

      if (!found) next

      if ($0 ~ /^[ \t]*$/) {
        if (started) blank++
        next
      }

      for (; blank > 0; blank--) print ""
      print
      started = 1
    }
  ' "$CHANGELOG"
}

publish() {
  case "$build_tool" in
    mix)
      mix deps.get
      mix hex.publish --yes "$@"
      ;;
    rebar3)
      rebar3 hex publish --repo "hexpm${organization:+:$organization}" --yes "$@"
      ;;
  esac
}

create_tag() {
  local message=${TAG_MESSAGE:-Release $tag}
  message=${message//\{tag\}/$tag}
  message=${message//\{version\}/$version}

  local object
  object=$(
    gh api --method POST "repos/$GITHUB_REPOSITORY/git/tags" \
      -f "tag=$tag" \
      -f "message=$message" \
      -f "object=$GITHUB_SHA" \
      -f "type=commit" \
      -f "tagger[name]=$GITHUB_ACTOR" \
      -f "tagger[email]=$GITHUB_ACTOR_ID+$GITHUB_ACTOR@users.noreply.github.com" \
      --jq .sha
  )

  gh api --method POST "repos/$GITHUB_REPOSITORY/git/refs" \
    -f "ref=refs/tags/$tag" \
    -f "sha=$object" \
    --silent
}

create_release() {
  local args=("$tag" --repo "$GITHUB_REPOSITORY" --title "$tag" --verify-tag)

  if [ -n "$CHANGELOG" ]; then
    args+=(--notes-file "$notes_file")
  else
    args+=(--generate-notes)
  fi

  case "$version" in
    *-*) args+=(--prerelease) ;;
  esac

  gh release create "${args[@]}"
}

temp_dir=$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/release-action.XXXXXX")
export PROJECT_FILE="$temp_dir/project"
notes_file="$temp_dir/notes.md"

detect_build_tool

case "$build_tool" in
  mix) read_mix_project ;;
  rebar3) read_rebar3_project ;;
esac

name=$(project_field name)
version=$(project_field version)

# Mix reads the organization from mix.exs. Rebar3 has no project setting for
# it and takes it from the organization input.

case "$build_tool" in
  mix) organization=$(project_field organization) ;;
  rebar3) organization=${ORGANIZATION:-} ;;
esac

tag="$TAG_PREFIX$version"

[[ "$name" =~ ^[a-z][a-z0-9_]*$ ]] ||
  fail "The package name \"$name\" isn't a Hex package name"

[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?(\+[0-9A-Za-z.-]+)?$ ]] ||
  fail "The version \"$version\" of $name isn't a Hex version"

[[ "$organization" =~ ^[a-z0-9_]*$ ]] ||
  fail "The organization \"$organization\" isn't a Hex organization name"

# A run for a pushed tag releases the version that the tag names

if [ "${GITHUB_REF_TYPE:-}" = tag ] && [ "$GITHUB_REF_NAME" != "$tag" ]; then
  fail "The workflow runs for the tag $GITHUB_REF_NAME, but the version of $name is $version, whose tag is $tag"
fi

{
  echo "version=$version"
  echo "tag=$tag"
} >> "$GITHUB_OUTPUT"

if [ "$DRY_RUN" != true ]; then
  require_oidc
  environment=$(job_environment) || fail "Could not read the job's OIDC token"

  [ -n "$environment" ] ||
    fail "The job has no GitHub environment. Set \"environment:\" on the job to the environment that the workload identity on hex.pm names"
fi

hex_status=""
hex_source=""
published=""
tagged=""
released=""

if [ -n "$organization" ]; then
  check_organization_package
else
  check_public_package
fi

exists published "$hex_status" "$hex_source" "$name $version"

# The GitHub release needs the tag, also when the action doesn't create it

if [ "$CREATE_TAG" = true ] || [ "$CREATE_RELEASE" = true ]; then
  exists tagged "$(github_status "repos/$GITHUB_REPOSITORY/git/ref/tags/$tag")" GitHub "the tag $tag"
fi

if [ "$CREATE_RELEASE" = true ]; then
  exists released "$(github_status "repos/$GITHUB_REPOSITORY/releases/tags/$tag")" GitHub "the release $tag"
fi

[ "$CREATE_TAG" = true ] && [ "$tagged" = false ] && needs_tag=true || needs_tag=false
[ "$CREATE_RELEASE" = true ] && [ "$released" = false ] && needs_release=true || needs_release=false

if [ "$published" = true ] && [ "$needs_tag" = false ] && [ "$needs_release" = false ]; then
  summary="$name $version is on Hex"
  [ "$CREATE_TAG" != true ] || summary+=", the tag $tag exists"
  [ "$CREATE_RELEASE" != true ] || summary+=", the GitHub release $tag exists"
  echo "$summary. Nothing to release"
  echo "released=false" >> "$GITHUB_OUTPUT"
  exit 0
fi

if [ "$needs_release" = true ] && [ "$tagged" = false ] && [ "$needs_tag" = false ]; then
  fail "The tag $tag doesn't exist, and the GitHub release needs it. Set the tag input to true, push the tag, or set the github-release input to false"
fi

if [ "$needs_release" = true ] && [ -n "$CHANGELOG" ]; then
  [ -e "$CHANGELOG" ] ||
    fail "$CHANGELOG doesn't exist. Set the changelog input to its path, or to an empty string to use notes that GitHub generates"

  changelog_section > "$notes_file"

  [ -s "$notes_file" ] ||
    fail "$CHANGELOG has no section with content for $version, expected a heading such as \"## v$version\""
fi

if [ "$DRY_RUN" = true ]; then
  if [ "$published" = false ]; then
    echo "Dry run: building $name $version without publishing it"
    publish --dry-run
  fi

  [ "$needs_tag" = false ] || echo "Dry run: would tag $GITHUB_SHA as $tag"
  [ "$needs_release" = false ] || echo "Dry run: would create the GitHub release $tag"
  echo "released=false" >> "$GITHUB_OUTPUT"
  exit 0
fi

if [ "$published" = true ]; then
  echo "$name $version is already on Hex"
else
  echo "Publishing $name $version to Hex"

  if [ "$WAIT" = true ]; then
    publish --wait
  else
    publish
  fi
fi

if [ "$needs_tag" = true ]; then
  echo "Tagging $GITHUB_SHA as $tag"
  create_tag
elif [ "$CREATE_TAG" = true ]; then
  echo "The tag $tag already exists"
fi

if [ "$needs_release" = true ]; then
  echo "Creating the GitHub release $tag"
  create_release
elif [ "$CREATE_RELEASE" = true ]; then
  echo "The GitHub release $tag already exists"
fi

echo "released=true" >> "$GITHUB_OUTPUT"
