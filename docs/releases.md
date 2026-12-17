# Releases

The [Release workflow](../.github/workflows/release.yml) builds the selected `main` commit for Apple Silicon, checks an independent rebuild, publishes a versioned disk image (`PoE2-Gamepad-vX.Y.Z-macOS-arm64.dmg`) and `SHA256SUMS`, then downloads them on a fresh macOS runner. Each release highlights the native Mac client build used for testing in its notes. Open the DMG, drag **PoE 2 Gamepad** to **Applications**, then eject the image. GitHub’s automatic source archives do not contain the app. A push or merge alone never publishes anything.

## Verify a download

Start in an empty directory. Choose a release with a DMG and independently check its commit on the release page. For v0.3.0 and earlier, follow the guide at that tag. GitHub CLI requires access to private releases.

```sh
repo=zees-dev/poe2-mac-gamepad
tag=$(gh release view --repo "$repo" --json tagName --jq .tagName)
gh release download "$tag" --repo "$repo" --pattern '*.dmg' --pattern SHA256SUMS
dmg=$(find . -maxdepth 1 -name 'PoE2-Gamepad-*.dmg' -print)
shasum -a 256 -c SHA256SUMS
sha=$(gh api "repos/$repo/git/ref/tags/$tag" --jq .object.sha)
echo "$sha"
```

Check for one DMG and an **OK** result. A checksum detects changes against a trusted digest. Someone who can replace both files can also replace the checksum. Compare the digest with the [Actions run](https://github.com/zees-dev/poe2-mac-gamepad/actions/workflows/release.yml) and inspect its **Verify published assets** job.

For releases that include GitHub build provenance, verify the disk image against the expected repository, workflow, branch and reviewed commit.

```sh
gh attestation verify "$dmg" --repo "$repo" \
  --signer-workflow "$repo/.github/workflows/release.yml" \
  --source-ref refs/heads/main --source-digest "$sha" --deny-self-hosted-runners
```

A valid attestation links the exact DMG to a GitHub Actions run. It does not audit the code, guarantee account safety or substitute for Apple notarization. Review the source, including the workflow and its pinned actions, at that commit. Stop on any discrepancy.

### Compare with your own build

Check the signature and compare the app copied from the disk image with a rebuild using the same version, Rust toolchain, macOS and Xcode. The build and comparison jobs print their compiler versions. Review the checked-out source before running its build.

```sh
gh repo clone "$repo" source -- --branch "$tag" --depth 1
test "$(git -C source rev-parse HEAD)" = "$sha" &&
  RELEASE_TAG="$tag" make -C source -j4 package &&
  RELEASE_TAG="$tag" source/tools/verify-dmg "$dmg" "source/dist/PoE 2 Gamepad.app"
```

No differences means the files inside both apps match byte for byte. Disk image metadata can vary between builds. A different SDK, compiler or system icon renderer can change output too. Investigate differences before running the app. An ad hoc signature checks integrity without establishing a publisher identity. The Rust core is linked into the bundled library. Players do not need Rust installed.

## Cut a release

Use the repository skill **$poe2-release** with an explicit release request. It compares the previous stable release to the full remote `main` SHA, confirms which client build was tested with that commit, proposes the SemVer increment and writes player-facing highlights. For a planning-only request it stops before dispatch. The agent passes the reviewed commit and `tested_build` to Actions so a branch change cannot silently change the release.

For manual operation, open **Actions → Release → Run workflow** on `main`. Set `tested_build` to the decimal client build number verified with that commit. Leave `tag` blank for the next stable patch, beginning at `v0.1.0`, or supply a higher `vX.Y.Z` for a minor or major release. `notes` and `expected_sha` are optional. The same workflow accepts dispatches through the GitHub CLI or API. All releases inherit repository visibility.

The release template includes the risk notice, **Highlights** and **Compatibility** with the tested client build in bold. GitHub appends generated release notes. You can edit the description later. Treat the published tag and binaries as fixed.

1. **Build** verifies the dispatched `main` commit and decimal `tested_build`, then checks out the commit with read-only access. It runs the tests, stamps the staged bundle, signs the app ad hoc, packages `PoE2-Gamepad-vX.Y.Z-macOS-arm64.dmg` and checks the Applications shortcut and a copy of the app from the read-only image. The app and the Applications shortcut must be the only visible items at the top level of the DMG. No game installation or account is needed.
2. **Compare** checks the original DMG digest on a fresh Mac, independently rebuilds the same commit and compares every file in the app. A difference stops publication before a tag is created.
3. **Publish** checks the artifact digest, visibility and head of `main` before creating provenance where supported. It rechecks visibility and the commit before reserving the tag. GitHub CLI uploads both files before publishing. Only this job has permission to publish.
4. **Verify published assets** resolves the tag, downloads the release, matches the original digest, checks the shortcut, bundle version and both signatures, and checks provenance when present. Wait for this job to pass before sharing a link.

Public builds require [GitHub artifact attestations](https://docs.github.com/en/actions/concepts/security/artifact-attestations). Private repositories need Enterprise Cloud for that feature. On a supported private repository set the Actions variable `PRIVATE_ATTESTATIONS=true` to enable it. Otherwise private releases use the checksum and independent rebuild without an attestation. Making an old private build public does not add an attestation retroactively.

**Failure recovery.** A failed run may already have created a tag, draft or published release. Inspect all three before acting. Retry only a failed verification job after a transient failure. Do not replace an existing tag or binary. A reserved tag without a release retires that version. Correct the failure in a new commit and choose a higher version. If the deliverable must change, release a new reviewed commit and version.

**Before public distribution**, obtain written guidance from GGG for this integration, source, distribution and screenshots. Configure Developer ID signing and Apple notarization for normal downloaded-app use. The local packager accepts `DEVELOPER_ID_APPLICATION` for opt-in signing. The workflow deliberately uses no personal signing identity. Timestamped signatures and stapling will require a separate pre-signing comparison step.
