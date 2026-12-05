# Release Papyrus

1. Open **Actions → Prepare release → Run workflow** on `master`. Choose a patch, minor, or major increment. Preview shows the selected development commit and proposed version/build.
2. Run again with preview disabled and enter reader-facing release notes. The release-author App opens a PR containing the version updates and notes. Review the included changes, version, Android build, and checks, then approve and merge using **Create a merge commit**.
3. Open **Release Papyrus** on the resulting `master` SHA. The image build and Android, Linux, Windows, and web packaging run in parallel. After the downloads are sealed, the server host verifies an encrypted backup by restoring it in isolation. Deployment checks the running image, revision, package version, and Alembic heads. Publication uses the original signed assets. Web and Play internal delivery each report their result.
4. Use **Re-run failed jobs** on the original release run after correcting the cause. The **Deliver published release** workflow can repeat delivery of a published tag to a single destination. Use the GitHub Release, live server/API and provider delivery results to confirm completion.

Feature PRs target `development`. Keep client and server API changes compatible with previously distributed apps. The client repository owns the public release tags, updater manifests, signing environment, and downloads. The server image remains `ghcr.io/papyrusreader/server`. See [client distribution](docs/RELEASING.md), [server deployment](server/deploy/README.md), and [backup recovery](tools/backup/R2_BACKUPS.md).

## Release configuration

- Restrict the `release` and `release-promotion` Actions environments to `master`. The latter contains the release-author App ID as `PAPYRUS_APP_ID` and its private key as `PAPYRUS_APP_PRIVATE_KEY`. Limit the installation to this repository with contents and pull requests write access. A maintainer approves the PR.
- Keep the existing signing, APT, endpoint, web SSH, and Play settings in `release`. Grant the repository Actions write access to the existing server GHCR package. Configure `SERVER_SSH_HOST` (user@host), `SERVER_SSH_KNOWN_HOSTS`, and the `SERVER_DEPLOY_KEY` secret for the host's forced deployment command.
- Install the reviewed host job and backup hook before the first release. Fetch the exact revision of the running legacy server image into the host checkout so its installed configuration can be compared before deployment. Keep credentials, databases, media and service state in their existing host directories.

## First monorepo promotion

Merge the import into `development` with a merge commit to retain the source histories. Bootstrap the workflows on `master` through a reviewed merge commit at the existing source version, then run **Release Papyrus** manually in rehearsal mode. Check image construction and signed artifact verification. Record the last published tag, legacy production manifest and highest Play build before preparing the first new version. Run a real release only after the legacy trigger is disabled and the host and package permissions are ready.

Resolve the requirements issue transfers and Pages domain cutover with the docs owner. Keep the legacy repository tags, GitHub Releases and source checkouts available through production verification. Archive the old repositories and disable the obsolete Octopus worker, OIDC trust and reviewer credentials only after the first successful delivery. Website releases run in the independent website repository.
