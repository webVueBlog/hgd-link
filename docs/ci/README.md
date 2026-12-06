# CI workflow (not enabled yet)

`macos-build.yml` is the prepared GitHub Actions workflow:

- runner: `macos-15`
- step: `./scripts/verify.sh --ci` (swift test, release build, version/artifact/site checks)
- no TCC-dependent self-test (hosted runners cannot grant Screen Recording/Accessibility)

The current maintainer token lacks GitHub's `workflow` scope, so this file lives
under `docs/ci/` and is not active. To enable it:

```bash
gh auth refresh -h github.com -s workflow
mkdir -p .github/workflows
cp docs/ci/macos-build.yml .github/workflows/
git add .github/workflows/macos-build.yml
git commit -m "ci: enable macOS build"
git push
```

The workflow runs the 13 protocol unit tests and a release build. Full
acceptance still requires a real Mac with screen recording/accessibility
permissions and, for two-Mac testing, a second machine.
