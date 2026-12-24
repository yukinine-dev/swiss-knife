# Contributing to Swiss Knife

Thanks for wanting to improve Swiss Knife! The project is fully open: **fork it, change it, build your own IPA, and share your improvements back through a Pull Request.** You do not need write access to this repository — everything is done from your own fork.

> 🇷🇺 Краткий туториал на русском: [`TUTORIAL_RU.md`](TUTORIAL_RU.md)

## Step-by-step: how to submit your changes

### 1. Fork the repository

Open [github.com/werpon2k16/swiss-knife](https://github.com/werpon2k16/swiss-knife) and press **Fork** (top-right corner). This creates your personal copy: `https://github.com/<your-username>/swiss-knife`.

### 2. Clone your fork

```bash
git clone https://github.com/<your-username>/swiss-knife.git
cd swiss-knife
```

### 3. Create a branch with a clear name

```bash
git checkout -b feature/my-new-feature
```

### 4. Make your changes

Edit the code, add new strings to `Swiss Knife/Resources/Localizable.xcstrings`, and test your changes. Build the IPA locally to make sure everything compiles:

```bash
chmod +x build_swissknife_ipa.sh
./build_swissknife_ipa.sh
# → SwissKnife.ipa
```

Requirements: macOS with Xcode and command line tools installed.

### 5. Commit and push to your fork

```bash
git add .
git commit -m "Add my new feature"
git push origin feature/my-new-feature
```

### 6. Open a Pull Request

1. Go to your fork on GitHub — you will see a **Compare & pull request** banner.
2. Make sure the base repository is `werpon2k16/swiss-knife` and the base branch is `main`.
3. Describe **what** you changed, **why**, and **how to test** it.
4. Press **Create pull request**.

CI and review are separate steps; publication is not automatic.

## What happens after you open a PR

1. **PR CI** runs the safety/policy tests, builds an unsigned IPA, and uploads an artifact.
   These ordinary PR artifacts are untrusted test builds, not reviewed releases.
2. **Review** comes before beta admission. A non-draft PR targeting `main` needs the
   `beta-approved` label and an independent reviewer with write/maintain/admin permission
   approving its exact current commit. `skip-beta`, stale approval, or an outstanding
   trusted changes-requested review blocks admission. New commits require new approval.
3. **Manual beta**: a maintainer starts `Beta Build` with that PR number. It builds only
   the approved SHA with read-only permissions and rechecks approval in a separate trusted
   job afterward. Forks are not scanned or merged automatically. There is no merge-all
   beta branch and no automatic pre-release publication or old-release deletion.
4. **Device validation**: inspect the SHA-named artifact and the final recheck result.
   If approval was revoked or the head moved, do not distribute the earlier artifact.
   A passing build is not proof of device safety.
5. **Stable release** uses a `v*` tag reachable from `main`, after safety/policy tests.
   Configure branch protection and required reviews on `main`; the workflow alone cannot
   enforce how commits reach that branch. Keep device validation separate from CI.

The reviewed beta workflow requires another trusted reviewer; self-approval is not
accepted. Missing API permissions or unavailable review data block admission.

Run checks locally with Swift 6.2+ and Python 3:

```sh
swift test
python3 -m unittest discover -s Tests/Policy -v
```

See [protection coverage and remaining work](docs/OPERATION_SAFETY.md) before changing
write, backup, cleanup, or restore behavior. New system operations must not be described
as recoverable merely because an original file was copied.

## What we welcome

- Bug fixes and stability improvements
- New localization strings (84 locales are supported)
- UI/UX polish that matches the existing design language
- New customization features and engine improvements
- Documentation, screenshots and guides
- Safety improvements (warnings, validation, rollback)

## Pull request checklist

- [ ] The project builds without new errors (`./build_swissknife_ipa.sh`)
- [ ] Changes are scoped to one feature/fix
- [ ] Existing behavior is preserved unless the PR explicitly changes it
- [ ] No unrelated formatting-only changes
- [ ] New user-facing strings are added to `Swiss Knife/Resources/Localizable.xcstrings`
- [ ] Risky operations have a confirmation/warning and a rollback path
- [ ] The PR description explains **what**, **why** and **how to test**

## Code style

- Follow the structure, naming and patterns of the surrounding code.
- Keep SwiftUI views small and composable.
- Prefer existing helpers/design components (`ActionRowLabel`, `RunningProgressBar`, `CatalogPrimaryButton`, etc.).
- Do not commit build artifacts (`SwissKnife.ipa`, `build/`, `DerivedData/`).

## Safety first

Swiss Knife touches system files. Test destructive operations on a spare device or simulator where possible. Never include private credentials, pairing files, UDIDs or personal data in a PR.

## Issues and ideas

Use GitHub Issues for bugs and feature requests. For open-ended questions and showcases, use GitHub Discussions.

By contributing you agree that your changes are released under the project's **AGPL-3.0** license.
