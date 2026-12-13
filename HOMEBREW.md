# Installing with Homebrew

This repository is its own Homebrew tap. The cask is `Casks/photodefrigifier.rb`, and there is no separate `homebrew-…` repository.

## Install

```sh
brew tap bradhannah/photodefrigifier https://github.com/bradhannah/PhotoDeFrigifier
brew install --cask bradhannah/photodefrigifier/photodefrigifier
```

- **Requirements:** macOS 26 on Apple silicon.
- **Trust:** Homebrew 6 and later only loads casks you have said you trust. Installing by the full name, as above, trusts this one cask and nothing else.

Upgrade:

```sh
brew upgrade --cask photodefrigifier
```

Uninstall:

```sh
brew uninstall --cask photodefrigifier
```

## What to expect

- **The app is not notarised.** It is signed ad hoc, so macOS would refuse to open a copy that carries the quarantine flag. The cask takes the flag off before the app is moved into `/Applications`. If macOS still refuses to open it, run `xattr -dr com.apple.quarantine "/Applications/PhotoDeFrigifier.app"`.
- **macOS asks for Photos access again after each upgrade.** To macOS, every ad-hoc build is a different app. Homebrew may also say that the app's signer changed, for the same reason.
- **Your review store is kept.** Upgrading, uninstalling and `brew uninstall --zap` all leave `~/Library/Application Support/PhotoDeFrigifier` alone. Delete that folder yourself if you want it gone.

A Developer ID signature with notarisation would remove both the quarantine step and the repeated Photos prompt.

## Making a release

Release from `main` with a clean tree. A tag and the files of a published release are never replaced: if something is wrong, release a new patch version.

1. **Set the version.** Change `CFBundleShortVersionString` and `CFBundleVersion` in `Config/PhotoDeFrigifier-Info.plist`, and get that onto `main`.
2. **Check it here.**

   ```sh
   make check
   ```

3. **Check it on GitHub.** This builds the archive there, uploads it to the run's own page, and publishes nothing. GitHub's Xcode can be older than yours, so code that builds here can fail there, and a tag whose build fails is spent: the fix would need a new patch version.

   ```sh
   gh workflow run release-macos.yml
   gh run watch
   ```

   A pull request that changes the code or the packaging gets the same trial build as its check. If the last pull request merged into `main` passed it and nothing has been pushed since, you can skip this step.

4. **Tag and push.** The tag must be `v` followed by the app's version.

   ```sh
   git tag v0.3.1
   git push origin v0.3.1
   ```

5. **Wait for the release.** The tag starts `.github/workflows/release-macos.yml`. It checks that the tag matches the app's version, runs the tests, builds the app, and publishes `PhotoDeFrigifier-macos-arm64.zip` and its checksum as a GitHub release.

   ```sh
   gh run watch
   ```

6. **Point the cask at it.** This copies the version and the checksum GitHub recorded for the published archive into `Casks/photodefrigifier.rb`. Commit that file and push it to `main`.

   ```sh
   make cask-pin
   ```

7. **Check the upgrade.**

   ```sh
   brew update
   brew upgrade --cask photodefrigifier
   ```

`make release-macos` builds the same archive locally, into `dist/`.

If Homebrew reports a SHA-256 mismatch, the cask was not pointed at the release: run `make cask-pin` again and push the change.
