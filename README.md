# release-action

A GitHub Action that releases a Hex package when a new version lands on the default branch, or when you push the version's tag. Merge a pull request that bumps the version in `mix.exs` or `src/<app>.app.src` and updates the changelog, and the action:

1. publishes the package and its docs to hex.pm with [Workload Identity](https://hex.pm/docs/workload-identity), without a stored key,
2. creates the annotated tag `v<version>` on the pushed commit,
3. creates the GitHub release `v<version>` with that version's section of `CHANGELOG.md` as its notes.

The action decides from state. Each step runs only when its result doesn't exist yet: the version isn't on hex.pm, the tag doesn't exist, the GitHub release doesn't exist. A push that doesn't change the version finds all three and does nothing. A run that failed halfway can be re-run and continues at the step that failed. Re-run the failed run and don't push a new commit instead: the tag is created on the commit of the run, so a run for a later commit would tag that commit while hex.pm has the package of the earlier one. Publishing comes first, so a failed publish leaves no tag and no GitHub release.

It supports Mix and Rebar3 projects, public packages and packages in an organization's repository. The job has to run in a GitHub environment, and the action fails when it doesn't. Tagging and the GitHub release can be turned off, see [Publish only](#publish-only).

## Usage

The action runs inside your job. Your workflow provides what an action can't set: the trigger, the environment, the permissions, the checkout, and Erlang with Elixir or Rebar3.

In the examples, replace `<commit SHA>` and `<version>` with the full commit SHA and the tag of the latest [release](https://github.com/hexpm/release-action/releases), see [Pin the action by commit SHA](#pin-the-action-by-commit-sha).

### Mix

`.github/workflows/release.yml`:

```yaml
name: Release

on:
  push:
    branches:
      - main

permissions:
  contents: read

# Two pushes in a row would otherwise both try to release the version
concurrency:
  group: release

jobs:
  release:
    name: Release
    runs-on: ubuntu-24.04
    timeout-minutes: 15
    # The GitHub environment that the package's workload identity on hex.pm names
    environment: release
    permissions:
      contents: write # create the tag and the GitHub release
      id-token: write # the OIDC token that mix hex.publish exchanges with Workload Identity
    steps:
      - uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1
        with:
          persist-credentials: false

      - uses: erlef/setup-beam@54075bcc5e249e4758d363f27d099f55d843f124 # v1.24.1
        with:
          otp-version: "28"
          elixir-version: "1.20"

      - uses: hexpm/release-action@<commit SHA> # <version>
```

The action runs `mix deps.get` and `mix hex.publish --yes --wait`, and only when the version isn't on hex.pm yet. `mix hex.publish` builds the docs with `mix docs`, so the project needs `ex_doc` or its own `docs` task.

### Rebar3

```yaml
name: Release

on:
  push:
    branches:
      - main

permissions:
  contents: read

# Two pushes in a row would otherwise both try to release the version
concurrency:
  group: release

jobs:
  release:
    name: Release
    runs-on: ubuntu-24.04
    timeout-minutes: 15
    # The GitHub environment that the package's workload identity on hex.pm names
    environment: release
    permissions:
      contents: write # create the tag and the GitHub release
      id-token: write # the OIDC token that rebar3 hex publish exchanges with Workload Identity
    steps:
      - uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1
        with:
          persist-credentials: false

      - uses: erlef/setup-beam@54075bcc5e249e4758d363f27d099f55d843f124 # v1.24.1
        with:
          otp-version: "28"
          rebar3-version: "3.28.0"
          install-hex: false

      - uses: hexpm/release-action@<commit SHA> # <version>
```

The action runs `rebar3 hex publish --repo hexpm --yes --wait`. The project's `rebar.config` must have `rebar3_hex` 7.5 or later in `project_plugins`, and a docs provider if the docs should be published:

```erlang
{project_plugins, [{rebar3_hex, "~> 7.5"}, rebar3_ex_doc]}.

{hex, [{doc, #{provider => ex_doc}}]}.
```

The action doesn't check for the plugin. Without it `rebar3 hex publish` fails with an unknown command before anything is published or tagged. A docs provider that needs Elixir, such as `rebar3_ex_doc` with some configurations, needs `elixir-version` in the `setup-beam` step.

### Release on a tag push

The workflow can run when you push the version's tag instead, for example when you tag releases yourself or with [git_ops](https://github.com/zachdaniel/git_ops). Change the trigger of the workflow above and leave the rest as it is:

```yaml
on:
  push:
    tags:
      - "v*"
```

The tag exists already, so the action publishes the package and creates the GitHub release, and doesn't tag. It fails before it publishes when the pushed tag isn't the tag of the project's version, which is `tag-prefix` followed by the version, so a tag pushed before the version was bumped publishes nothing.

The GitHub environment has to allow the tag. Under "Deployment branches and tags", add a rule of the type "Tag" with the pattern `v*`, in place of the default branch. Anyone who can push a tag can then start a release, where a branch push releases only what the default branch's protection let in. To limit who can create release tags, add a tag ruleset under Settings > Rules > Rulesets that targets `v*` and restricts creations. Required reviewers on the environment approve only tag pushes, so each approval is for a release.

The tag exists before anything is published, so a failed publish or a rejected staged release leaves a tag for a version that isn't on hex.pm. Re-run the job after fixing the cause, or delete the tag and push it again on a fixed commit.

### Publish only

Set `tag` and `github-release` to `false` and the action only publishes to Hex. It doesn't read or create a tag or a GitHub release, and doesn't read the changelog:

```yaml
      - uses: hexpm/release-action@<commit SHA> # <version>
        with:
          tag: false
          github-release: false
```

The job then needs `contents: read` in place of `contents: write`. The GitHub environment and Workload Identity are still required.

Either input can be turned off alone. With `github-release: false` the action publishes and tags. With `tag: false` it publishes and creates the GitHub release for a tag that exists already, as on a tag push, and fails before it publishes when the tag doesn't exist.

### Pin the action by commit SHA

Every action and process in a job with `id-token: write` can request the job's OIDC token. The job can publish your package, so reference every action by a full commit SHA, and not by a tag or a branch. A tag can be moved to other code, a commit SHA can't. Add the version as a comment after the SHA, as the examples do, so Dependabot can update both in your workflow.

## Setup

The action publishes with [Workload Identity](https://hex.pm/docs/workload-identity) only. It doesn't support an API key such as `HEX_API_KEY`. The hex.pm documentation explains how to set a workload identity up: [Configure a workload identity](https://hex.pm/docs/workload-identity#configure-a-workload-identity) for a package, and [Organization workload identities](https://hex.pm/docs/workload-identity#organization-workload-identities) for an organization. In short:

1. **Publish the first release by hand.** A workload identity can't create a public package. Run `mix hex.publish` or `rebar3 hex publish` once with your own account.

2. **Create the GitHub environment.** In the repository on GitHub, open Settings > Environments > New environment and name it `release`. Hex requires an environment for a public repository. Under "Deployment branches and tags", select "Selected branches and tags" and add the default branch, so only a push to it can run the job. For a workflow that runs on a tag push, add the tag pattern instead, see [Release on a tag push](#release-on-a-tag-push). With [staged publishing](https://hex.pm/docs/workload-identity#staged-publishing) enabled, leave required reviewers out and approve each release on hex.pm. Without staged publishing, add required reviewers if a person should approve releases, but they have to approve every push to the default branch, also the ones that release nothing.

3. **Add the workload identity on hex.pm.** You need to be a full owner of the package and have two-factor authentication enabled. Open the package page, go to Settings > Workload identities, and fill in:

   - Repository owner: the GitHub user or organization, for example `hexpm`
   - Repositories: the repository name without the owner, for example `hex_core`
   - Workflow: the workflow's filename, for example `release.yml`. It's case-sensitive
   - Environment: `release`

   For a package owned by an organization on hex.pm, an organization workload identity with the `write` role that covers public packages works as well.

4. **Add the workflow** from [Usage](#usage) under the filename the workload identity names.

Requirements of the job:

- OTP 27 or later. The Hex clients need it to read the OIDC token.
- Hex 2.7 or later for Mix, which `setup-beam` installs by default, or `rebar3_hex` 7.5 or later for Rebar3.
- No Hex credential: no `HEX_API_KEY`, no `mix hex.organization auth` key, no `mix hex.user auth` session. The clients only use Workload Identity when none is configured, and a leftover key publishes under that key. A run that used Workload Identity prints "Authenticated with Workload Identity".
- A `push` trigger. Hex rejects OIDC tokens from `pull_request_target` and `workflow_run` workflows.
- `permissions: contents: write` and `id-token: write` on the job. `contents: read` is enough with `tag: false` and `github-release: false`.
- `environment:` on the job. See [Environment](#environment).
- `curl` and `jq`, which GitHub's runners have.

The tag is created through the GitHub API with the job's token, so the checkout needs neither `fetch-depth: 0` nor persisted credentials. A tag created with `GITHUB_TOKEN` doesn't trigger other workflows, so a workflow with `on: push: tags` doesn't run for it.

## Inputs

| Input | Default | |
| --- | --- | --- |
| `build-tool` | detected | `mix` or `rebar3`. Detected from `mix.exs` or `rebar.config`. Required when the project has both |
| `working-directory` | `.` | Directory of the project |
| `organization` | | Rebar3 only, ignored for Mix. Hex organization whose repository the package is published to. See [Organization packages](#organization-packages) |
| `changelog` | `CHANGELOG.md` | Path of the changelog, relative to the working directory. An empty string uses notes that GitHub generates |
| `tag-prefix` | `v` | The tag is the prefix followed by the version |
| `tag-message` | `Release {tag}` | Message of the annotated tag. `{tag}` and `{version}` are replaced |
| `tag` | `true` | `false` doesn't create the tag. See [Publish only](#publish-only) |
| `github-release` | `true` | `false` doesn't create the GitHub release and doesn't read the changelog. See [Publish only](#publish-only) |
| `wait` | `true` | Wait for a release that hex.pm holds for approval. See [Hex](#hex) |
| `dry-run` | `false` | `true` builds the package with the build tool's `--dry-run` and prints what would be tagged and released. It publishes and creates nothing |

## Outputs

| Output | |
| --- | --- |
| `version` | Version of the project, for example `1.2.0` |
| `tag` | Tag of that version, for example `v1.2.0` |
| `released` | `true` when this run published to Hex, created the tag or created the GitHub release. `false` when the version on hex.pm and the tag and the GitHub release that the `tag` and `github-release` inputs ask for existed already, and on a dry run |

## Behavior

### Environment

Every run that isn't a dry run fails when the job has no GitHub environment, also when there's nothing to release, so a workflow without `environment:` fails on its first push. An environment is where GitHub restricts which branches can run the job and who has to approve it, and hex.pm requires one in the workload identity of a public repository.

An action can't read the job's environment from the workflow, so it requests an OIDC token from GitHub and reads the `environment` claim, the same claim hex.pm matches. The token is requested for the audience `release-action`, which no service accepts. The action checks that an environment is set, not which one and not its protection rules. hex.pm checks the name against the workload identity.

### Version

For Mix the action loads `mix.exs` and reads `version` from the project, and the package name from `package: [name: ...]` or `app`. Dependencies aren't needed for that. Umbrella projects aren't supported.

For Rebar3 the action reads `vsn` from the single `src/*.app.src` file, and the package name from `pkg_name` or the application name. `vsn` must be a string such as `"1.2.0"`. The action fails for `{vsn, git}`, `{vsn, semver}`, `{vsn, {cmd, ...}}` and the like, because those derive the version from the tag that the action is supposed to create. It also fails when there's a `.app.src.script` file, or more than one `.app.src` file.

Every version that isn't on hex.pm gets published, pre-releases included. Don't keep a version such as `1.3.0-dev` on the default branch between releases. A version with a pre-release part, such as `1.3.0-rc.1`, becomes a GitHub pre-release.

### Hex

The action asks `https://hex.pm/api/packages/<name>/releases/<version>` whether the version exists. A 200 skips the publish, a 404 publishes, and any other answer fails the run before anything is done.

With [staged publishing](https://hex.pm/docs/workload-identity#staged-publishing) on for the package, the publish is held until an owner approves it on hex.pm. By default the action publishes with `--wait`, so the job waits for that approval and creates the tag and the GitHub release after it. The job fails when the staged release is rejected or expires, or when the job's `timeout-minutes` passes first. Set `timeout-minutes` to the longest time an approval may take, and re-run the job after approving a release it stopped waiting for.

With `wait: false` the action publishes without `--wait`. The job doesn't wait, and it creates the tag and the GitHub release while hex.pm still holds the release. A rejected release then leaves a tag and a GitHub release for a version that isn't on hex.pm, and until the release is approved a later push fails at the publish step, because hex.pm refuses a version that's being published. Without staged publishing the input changes nothing.

The action only asks about the package, not its docs. When the package was published and the docs upload failed, a re-run skips the publish and the docs stay missing. Publish them by hand with `mix hex.publish docs` or `rebar3 hex publish docs`.

### Organization packages

A Mix project names the organization in `mix.exs`, and the action reads it from there. The `organization` input is ignored for Mix:

```elixir
package: [organization: "acme"]
```

Rebar3 has no project setting for the organization, so a Rebar3 project sets the `organization` input:

```yaml
      - uses: hexpm/release-action@<commit SHA> # <version>
        with:
          organization: acme
```

For Rebar3 the action publishes with `rebar3 hex publish --repo hexpm:acme`. The organization needs a workload identity with the `write` role that covers private packages, added by an organization admin on the "Workload identities" page of the organization dashboard. See [Organization workload identities](https://hex.pm/docs/workload-identity#organization-workload-identities).

The Hex API doesn't tell a workload identity whether a release exists, so for these packages the action exchanges the job's OIDC token for a token that fetches from the organization's repository, and asks `https://repo.hex.pm/repos/<organization>/tarballs/<name>-<version>.tar`. A dry run does this too, so it needs `id-token: write` and the workload identity for an organization package.

### Tag

The tag is annotated and points to the commit that triggered the workflow (`GITHUB_SHA`). Its tagger is the user who triggered the workflow (`GITHUB_ACTOR`), for a merged pull request the user who merged it, with their GitHub noreply address. The tag isn't signed. On a tag push the tag exists already and the action leaves it as it is.

### Release notes

The notes are the lines under the changelog heading that names the version, up to the next heading of the same or a higher level. The heading can have any level and these forms: `## v1.2.0`, `## 1.2.0`, `## [1.2.0]`, `## [v1.2.0](<compare URL>)` as git_ops writes it, each optionally followed by more text such as ` (2026-12-10)` or ` - 2026-12-10`, or the tag itself for another `tag-prefix`.

When the changelog file doesn't exist, or has no section with content for the version, the run fails before it publishes, so a release never goes out without its notes. Add the section and push again. To release without a changelog, set `changelog: ""` and GitHub generates the notes from the merged pull requests.

The changelog is only read when the GitHub release doesn't exist yet, and not with `github-release: false`.

### Adopting the action in an existing repository

On the first push after adding the workflow, the action creates whatever is missing for the current version. For a version that's on hex.pm and tagged, but has no GitHub release, it creates the GitHub release. Existing tags are left as they are, lightweight or annotated.

## Versions

Releases of the action are tagged `v1.0.0`, `v1.1.0` and so on, and listed in the [changelog](CHANGELOG.md). The tag `v1` moves to the latest `v1.x.y` release. Reference the action by the commit SHA of a release all the same, see [Pin the action by commit SHA](#pin-the-action-by-commit-sha).

### Releasing the action

1. Add a section headed `## v1.1.0` for the new version at the top of [CHANGELOG.md](CHANGELOG.md) and merge it to `main`. The [Release workflow](.github/workflows/release.yml) creates a draft for that commit with the section as its notes. It leaves existing drafts, releases and tags unchanged.

2. Edit the draft under [Releases](https://github.com/hexpm/release-action/releases), review the notes, select **Publish this Action to the GitHub Marketplace**, choose the category and click **Publish release**.

3. The [Release workflow](.github/workflows/release.yml) then points the major version tag, `v1` for `v1.1.0`, to the release. It doesn't run for a pre-release.

## Development

```
$ test/run.sh
$ shellcheck release.sh .github/draft-release.sh test/run.sh test/bin/*
```

`test/run.sh` runs `release.sh` against the projects in `test/fixtures` with the fake `gh`, `curl`, `mix` and `rebar3` in `test/bin`, which keep the state of hex.pm and GitHub in files. The versions are read with the real `elixir` and `erl`, so both need to be installed, and `jq`. CI also runs the action with `dry-run: true` on both fixtures with the real tools.

## License

Apache-2.0, see [LICENSE](LICENSE).
