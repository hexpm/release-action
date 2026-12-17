# Changelog

## Unreleased

* Support workflows that run on a push of the version's tag. The action fails before it publishes when the pushed tag isn't the tag of the project's version
* Add the `tag` and `github-release` inputs. Setting both to `false` publishes to Hex without creating a tag or a GitHub release

## v1.0.0

* Publish a Mix or Rebar3 package and its docs to hex.pm with Workload Identity, create the annotated tag and create the GitHub release with the version's changelog section as its notes, each only when it doesn't exist yet
