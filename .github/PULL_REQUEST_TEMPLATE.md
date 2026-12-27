## What and why

<!-- What does this change, and why is it needed? -->

## Checklist

- [ ] `shellcheck -s bash engine/wisp.sh scripts/*.sh tests/*.sh` prints nothing
- [ ] `engine/wisp.sh --self-test` passes
- [ ] `tests/e2e.sh`, `tests/apps.sh`, `tests/app.sh` and `tests/update.sh` pass
- [ ] If this changes what can be deleted: I added *refuse* / *allow* cases to `--self-test` and a survives/removed
      case to `tests/e2e.sh`, and updated `docs/SAFETY.md`
- [ ] User-visible change: added a line under **Unreleased** in `CHANGELOG.md`

Thanks for contributing. The maintainer reviews and merges every pull request.
