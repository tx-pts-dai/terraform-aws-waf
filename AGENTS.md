# Agent instructions

## Releasing

- Every push to `main` runs `.github/workflows/release.yaml`, which tags `vX.Y.Z` and
  publishes the GitHub Release from the conventional commits since the last tag. Don't
  tag by hand.
- The commit title that lands on `main` sets the bump: `feat!:` or a `BREAKING CHANGE:`
  footer is major, `feat:` minor, `fix:`/`perf:`/`revert:` patch. `chore:`, `docs:`, `ci:`,
  `refactor:`, `test:`, `style:` and `build:` don't release.
- Running the workflow by hand from another branch publishes a pre-release instead:
  tag `v<next version>-<branch>.<run number>`, e.g. `v10.4.0-feat-new-rule.57`. Pin it
  with an exact `version = "10.4.0-feat-new-rule.57"`; Terraform never picks a
  pre-release through a range constraint.
- `CHANGELOG.md` is written by hand and not touched by the workflow. Add the entry for
  the version the PR will produce in the same PR.

## Preparing a new version

- `examples/complete/current` uses the latest **released** module from the registry
  (`tx-pts-dai/waf/aws` and `tx-pts-dai/waf/aws//modules/ip_list_fetcher`).
  `examples/complete/next` uses the local source and shows unreleased features.
- After a release is published, bump every module `version` in
  `examples/complete/current/main.tf` to it in a follow-up `chore:` PR, and remove the inputs that
  release dropped (its CHANGELOG "Breaking changes"). Don't add unreleased features there.
- Run `terraform init -upgrade -backend=false` in `examples/complete/current` before
  validating. The cached `.terraform` keeps the old module version, and `terraform validate`
  fails with "Module version requirements have changed". Then run `pre-commit run --all-files`.
