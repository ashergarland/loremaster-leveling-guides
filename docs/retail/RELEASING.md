# Releasing Loremaster Leveling Guides

**A maintainer chooses when to publish on GitHub. Publishing a stable release automatically submits its player ZIP to CurseForge for review.** Building locally, pushing commits or tags, saving a draft, and publishing a prerelease do not submit anything.

The private `loremaster-leveling-guides-dev` repository builds the packages. The public `loremaster-leveling-guides` repository hosts the corresponding framework source, release downloads, and [upload workflow](../../.github/workflows/curseforge.yml). The workflow does not need access to the private repository.

## Build and publish

1. From the private development repository root, run `npm run release` for the tested version, using the same guide selection as the playtest build. If that build used a custom `LLG_PACK_REPO`, use it again. The release command does not increment the version or upload anything. It writes two files to `tools\retail\package\dist` and prints their SHA-256 checksums:

   | Asset | Purpose |
   | --- | --- |
   | `LoremasterLevelingGuides-X.Y.Z.zip` | Installable package: runtime and official guides, without the private recorder. |
   | `LoremasterLevelingGuides-X.Y.Z-framework-source.zip` | Matching framework source. This is not an addon and is not uploaded to CurseForge. |

2. Update the public repository with the matching framework source snapshot. Preserve the public README and `.github` workflow, and keep private guide sources, recorder data, and development tooling out of the public tree. Commit and push the snapshot to public `main`. The release tag should point to that commit, which must include the upload workflow.
3. In [GitHub Releases](https://github.com/ashergarland/loremaster-leveling-guides/releases), create a draft for `vX.Y.Z`, where `X.Y.Z` matches the player ZIP and runtime TOC version. Write the release notes; the workflow uses them as the CurseForge changelog and adds a link to the matching framework source.
4. Attach **both ZIPs** to the draft and wait for the uploads to finish. Do not use GitHub's generated “Source code” archives in place of either asset. For a friends-only testing build that can be public on GitHub, mark it as a **prerelease** to skip CurseForge. For a stable release, leave that box unchecked and click **Publish release** when ready.
5. Open [Actions → Upload to CurseForge](https://github.com/ashergarland/loremaster-leveling-guides/actions/workflows/curseforge.yml) and check the run summary. The workflow verifies the player ZIP's checksum and contents, resolves the Retail game version from the packaged TOCs, and submits the unchanged ZIP as a Release to [CurseForge project 1910802](https://www.curseforge.com/wow/addons/loremaster-leveling-guides). A successful run returns a CurseForge file ID. Check the project's **Files** tab for moderation status; a successful upload does not mean the file is public yet.

Publish through the GitHub UI or an authenticated local `gh` session. If a different GitHub Actions workflow publishes the release using its built-in `GITHUB_TOKEN`, [GitHub does not start the release-triggered workflow](https://docs.github.com/en/actions/how-tos/write-workflows/choose-when-workflows-run/trigger-a-workflow#triggering-a-workflow-from-a-workflow).

## One-time configuration

- In the CurseForge project's **Source** tab, point to the public repository and keep **Automatic Packaging → No automatic packaging** selected. CurseForge's source packager cannot build the complete player ZIP from the framework-only public repository.
- In the public GitHub repository, keep the [CurseForge author API token](https://authors.curseforge.com/#/settings/api-tokens) under [Settings → Secrets and variables → Actions](https://github.com/ashergarland/loremaster-leveling-guides/settings/secrets/actions) as `CURSEFORGE_API_TOKEN`. Store the token only in the secret, never in source or release notes.

## Check or recover a missed upload

1. Check the GitHub release tag and both assets. If an asset was missing when the release was published, attach it before continuing; editing the release does not trigger a new upload.
2. Open **Actions → Upload to CurseForge → Run workflow**, select `main`, and enter the published stable tag. Leave **dry run** checked to validate the package, token, and Retail version without uploading.
3. Before submitting, check the CurseForge **Files** tab, including pending files. If the version is absent and no submission for it is in progress, start a **new** manual run with **dry run** unchecked. Do not use **Re-run jobs** for a live upload: the workflow blocks reruns because a failed or timed-out request may already have been accepted.

If the dry run fails, use the run log to identify the failed check. Fix the release assets, secret, or supported Retail version as appropriate; do not relabel a package as a different game version just to make it upload.
