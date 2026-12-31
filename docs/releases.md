# Signatures and new OpenWrt releases

- [What the signature proves](#what-the-signature-proves)
- [New OpenWrt releases](#new-openwrt-releases)

## What the signature proves

GitHub builds every package from this repository. The feed is published only after all tests have passed. The package list is signed with this project's key, and `apk` refuses packages that were changed after signing.

The signature proves that a package comes from this project and was not changed on the way. It does not prove that the code is good. The code is in this repository for you to read, and [Building, tests and sources](development.md) shows how the packages are made and checked.

## New OpenWrt releases

This part is for the maintainer. New stable 25.12 releases are added automatically, usually within a day.

**Looking for a release.** The `new-release` workflow runs every day, and on demand from the Actions tab. It reads the list on downloads.openwrt.org and ignores release candidates and snapshots. A release counts when everything the build and the tests read is published: the signed checksums, the SDK, the test rootfs and all package indexes, including the kernel modules and the `aarch64_generic` feeds. Only releases newer than the newest one in `RELEASES` count. An unfinished one holds back those after it. The code is `scripts/detect-releases.sh`, its tests are `tests/releases.sh`.

**Adding it.** The workflow builds, signs and tests the packages of all releases. When every test has passed, it publishes the feed and then adds the release to `RELEASES` in `versions.env` with a commit by `github-actions[bot]`. If anything fails, nothing is committed, GitHub emails the owner, and the next day's run tries again.

**When a run fails,** open it in the Actions tab and read the failed job. Typical causes:

- The files of the release are not fully published yet. The next run succeeds.
- The new release needs a change in a package or a patch. Fix it and push; a normal push builds all releases.
- `master` changed during the run. Start `new-release` again.

**By hand:** put the release into `RELEASES` in `versions.env` and push.

GitHub switches off scheduled workflows after 60 days without activity in the repository, without telling anyone. If there was no run for two months, start `new-release` by hand or push a commit. A scheduled run that waits for another deployment can be cancelled by a newer push; it then shows as cancelled, and the next day's run tries again.
