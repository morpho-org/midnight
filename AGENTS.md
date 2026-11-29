## Review guidelines

Flag notably these issues:
- Typos, broken links, and inconsistent formatting
- State not being fully reconstructible through events
- Caller being ambiguous and not being logged
- Outdated documentation
- Inconsistent naming
- Major issues in tests
- Major gas optimizations
- Readability issues

Don't flag breaking changes, the code is not in production and will be immutable.
Flag all issues, including those that were not introduced in this commit or pull request.

## Agent guidance

- `.github/workflows/forge-old.yml` is a backup CI running an older, pinned forge version. Bugs in that forge version are expected: don't report or warn about them.
- `CERTORAKEY` exposure in the Certora workflow is an accepted low-impact risk. Do not add dependency hardening solely to protect it; assess verification integrity and other credentials separately.

## Regular CI check

Pinned versions should not be updated unless certora-cli requires new versions or a pinned program has a bug that affects the CI. certora-cli can float.

Software installed from the runner image does not need to be checked, since we trust the image in the first place.

The goal is to avoid a wrongly green CI. Leaking keys & repo content is not critical.

If the CI or the CI check section of AGENTS.md of one of the repos has changed since your last check, propagate the change to the other repos if it makes sense. Otherwise the difference should be justified by a comment.

Do not report:
- A download failure that passes on a later run.
- A change applied the same way in every repo.

Allowed differences:
- CI or foundry.toml settings where the difference is explained by a comment above, or that follow from what the repo contains (like no Certora, different solc versions, compiler settings, Makefile needs, etc.).
- `certora/Makefile` layouts.

## Licences

`Midnight.sol`, `BlueBuyCallback.sol`, `BlueBuyCallbackFactory.sol`, and `BlueFallbackRolling.sol` are under BUSL-1.1 (see [LICENSE](./LICENSE)). All other files authored for this repository are under MIT (see [LICENSE-MIT](./LICENSE-MIT)).
