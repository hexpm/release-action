# Changelog

## Unreleased

* Support workflows that run on a push of the version's tag. The action fails before it publishes when the pushed tag isn't the tag of the project's version

## v1.0.0

* Publish a Mix or Rebar3 package and its docs to hex.pm with Workload Identity, create the annotated tag and create the GitHub release with the version's changelog section as its notes, each only when it doesn't exist yet
