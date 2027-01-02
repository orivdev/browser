# Releasing Oriv for Mac

Oriv for Mac ships as a notarized DMG on GitHub Releases. Sparkle updates installed copies from the feed at `https://oriv.dev/appcast.xml`. Only the `OrivReleaseMac` scheme (ContinuityRelease configuration) has a feed URL. Development, test and ad-hoc builds never start the updater.

## One-time setup on the release Mac

1. **Developer ID Application certificate.** Only the team's Account Holder can create it. In Xcode, open **Settings → Accounts**, select the team and choose **Manage Certificates… → + → Developer ID Application**. The certificate and its private key go into the login keychain. Back them up with **Export…** (a password-protected `.p12`) somewhere safe.
2. **Notarization credentials.** In App Store Connect, open **Users and Access → Integrations → App Store Connect API**. Create a team key with the Developer role and download the `.p8` file; you can download it only once. Then store it in the keychain:

   ```
   xcrun notarytool store-credentials oriv-notary --key AuthKey_<KEY_ID>.p8 --key-id <KEY_ID> --issuer <ISSUER_ID>
   ```

   Keep the `.p8` file somewhere private, or delete it after storing.
3. **Sparkle signing key.** It's already created on the release Mac (login keychain item `https://sparkle-project.org`). Its public half is `ORIV_SPARKLE_PUBLIC_KEY` in `project.yml`. Back up the private half, because without it no installed copy can be updated:

   ```
   build/tests-mac/SourcePackages/artifacts/sparkle/Sparkle/bin/generate_keys -x sparkle-private-key.txt
   ```

   Store that file in your password manager, then delete it. When `sign_update` first asks for keychain access, choose **Always Allow**.

## Each release

1. Set `MARKETING_VERSION` and a higher `CURRENT_PROJECT_VERSION` in `project.yml` for both apps. Run `xcodegen generate`, and add a `## <version>` section to `docs/releases/CHANGELOG.md`.
2. Commit, then run `ORIV_DEVELOPMENT_TEAM=<team> scripts/release-mac.sh` from a clean checkout of that commit. It runs the release script from the OrivKit version pinned in `project.yml` ([orivdev/kit](https://github.com/orivdev/kit), `tools/release-mac.sh`) with this app's settings in `Config/release.env`. The script:
   - refuses a dirty checkout, an existing tag, or an OrivKit that isn't pinned to an exact version;
   - archives a universal build and exports it with Developer ID;
   - checks the signature, Hardened Runtime, sandbox and production iCloud entitlements (and no `get-task-allow`), the feed URL, the version and build, and both architectures;
   - notarizes and staples the app;
   - builds, signs, notarizes and staples the DMG, then checks it with Gatekeeper;
   - signs the DMG for Sparkle and adds it to `site/appcast.xml` in the website repo, [orivdev/oriv.dev](https://github.com/orivdev/oriv.dev). It expects a checkout at `../oriv.dev`; set `ORIV_SITE_DIR` to use another.

   `--verify-only` stops after the checks, without notarizing or touching the feed, to test a build.
3. To publish, run step 2 with `--publish`: after the DMG it also tags `v<version>`, pushes the tag and creates the GitHub **prerelease** with the DMG and its `.sha256`, using that version's changelog section as notes. Or do that by hand.
4. In orivdev/oriv.dev, commit `site/appcast.xml` and point the **Download DMG** link in `site/index.html` at the new DMG. GitHub's `/releases/latest` skips prereleases, so the link names the version. Merge to `main`, and that repo's Pages workflow publishes the feed, at which point installed copies see the update.

Publish the GitHub release before the appcast reaches oriv.dev, so the DMG link works when Sparkle first sees it.

## Reading a Mac crash report

Keep each released `.xcarchive` in permanent storage outside temporary folders, build cleanup directories and disposable worktrees. Keep the original archive for every build you ship. Rebuilding the same source can give the binary a different UUID.

Save the text from the GitHub issue or the complete report exported by Oriv as a text file. Never ask someone to post the original macOS `.ips` file. On a Mac with Xcode, run

```sh
python3 scripts/symbolicate-crash-report.py --self-test
python3 scripts/symbolicate-crash-report.py report.txt "/Volumes/Releases/Oriv 1.7.1 (110) Mac.xcarchive"
```

You can give several `.xcarchive` or `.dSYM` folders from your own builds. The script matches UUID and architecture with `dwarfdump`, then passes image offsets to `atos -offset`. It leaves unmatched frames as printed, including Apple frameworks for which you have no symbols. If no frames resolve, check that the report includes an Oriv frame and that the archive matches the exact build. A shortened issue may need the complete filtered report.

## Versions

`docs/releases/history.json` maps every private build (0.5.0–0.29.0) to its commit, and each has a `v<version>` tag. The public beta ran from 0.30.0 to 0.30.48, and 1.0 followed it. Versions before it were never distributed.

# Releasing Oriv for iPhone

The iPhone app (`com.santhoshbalaji.oriv.ios`) is iPhone-only and goes out through TestFlight, then the App Store. It meets Apple's default-browser requirements: http/https schemes, WebKit only, a start page with an address field, and no full photo-library, always-on location, HomeKit, Bluetooth or Health permissions. Apple granted the default-browser entitlement (`com.apple.developer.web-browser`) for this bundle ID in December 2026. It is in `Apps/iOS/ContinuityRelease.entitlements`, and the release script refuses to upload a build whose signature lacks it.

## One-time setup

1. Create the app in App Store Connect: **Apps → + → New App**, platform iOS, bundle ID `com.santhoshbalaji.oriv.ios`.
2. Put the App Store Connect API key at `$HOME/.appstoreconnect/private_keys/AuthKey_<KEY_ID>.p8` on the release Mac (mode 600). The same key also serves notarization.

## Each upload

Use a `CURRENT_PROJECT_VERSION` higher than any build already uploaded. Commit, then run:

```
ORIV_DEVELOPMENT_TEAM=<team> ORIV_ASC_ISSUER_ID=<issuer> scripts/release-iphone.sh
```

The script archives the ContinuityRelease build, then checks the bundle ID, build number, iPhone-only device family, the privacy manifests of the app and its AutoFill extension, the default-browser privacy rules and that no private WebKit names are inside. It then uploads to App Store Connect. The build appears in TestFlight after Apple processes it. External testers and a public link need Beta App Review once per version. The App Store page's text, answers and checklist are in [app-store/listing.md](app-store/listing.md).

## Disk space

A release's rebuildable build files take about 1.5 GB. After a successful `--publish`, `release-mac.sh` deletes `build/release/DerivedData`. After a confirmed upload, `release-iphone.sh` deletes `build/iPhoneReleaseDerivedData`. Nothing is deleted when a release fails, stops before publishing, or only verifies.

Keep the `.xcarchive` folders in `build/release/` and `build/release-iphone/`: their dSYMs are needed to read crash reports. `scripts/test-release-cleanup.sh` checks all of this in a second without making a release.
