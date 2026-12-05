# Release Papyrus

Feature PRs target `development`. The client, reader and server ship together from one reviewed commit on `master`. Keep API and sync changes compatible with previously distributed apps. The public website has its own release process.

## Prepare and approve a release

1. Open **Actions → Prepare release → Run workflow** on `master`. Choose a patch, minor or major increment and leave **preview** selected. The summary shows the development commit, proposed version and Android build. The build advances beyond the committed build, previous release tags and the highest build on Play.
2. Run **Prepare release** again with **preview** cleared and enter reader-facing notes. The release-author App opens a PR against `master` with the selected development changes, version updates and notes. Review the comparison with the last published release and the required CI check. Approve and merge using **Create a merge commit**.
3. Follow **Release Papyrus** on the resulting `master` commit. It builds the server image and client packages in parallel and seals the downloads. The host verifies an encrypted backup by restoring it in isolation, deploys the digest-qualified server image and checks the live revision, package version and Alembic heads. Publication uses the sealed assets. Web and Play internal delivery each report their result.
4. Confirm the GitHub Release tag and manifest revision match the approved commit. Check the live server and web revisions and the Play internal version code and bundle checksum. Run the relevant [device update checks](docs/UPDATE_TESTING.md) to verify upgrades on existing installations.

An open proposal stays on its original development commit. To recover an interrupted preparation, rerun with the same increment and notes. To replace a candidate, close its unmerged PR, merge the correction into `development` if needed, and run preparation again. The new proposal gets its own branch and review. Port production hotfixes to `development`. Version stamps and release notes are written by the promotion workflow.

## Rehearsal and recovery

- To test packaging, run **Actions → Release Papyrus → Run workflow** on `master` with **rehearsal** selected. It builds the server image and seals the client artifacts. Production deployment starts when a version change reaches `master`.
- If a build, deployment or publication fails, correct the cause and choose **Re-run failed jobs** on the original release run. An interrupted GitHub draft resumes from the original sealed files after checking their contents. If those files are unavailable, inspect the draft and prepare a fresh version and Android build. Published tags and assets are immutable.
- If the GitHub Release is already published, run **Actions → Deliver published release → Run workflow** on `master`. Enter its exact `vMAJOR.MINOR.PATCH+BUILD` tag and select `web`, `play` or `all`. Delivery downloads the existing assets and verifies their manifest and checksums. Historical releases without a manifest require a new versioned release. For recovery of running services, follow [server recovery](server/deploy/README.md#updating-and-recovery), [backup recovery](tools/backup/R2_BACKUPS.md) or [web rollback](docs/RELEASING.md#web-deployment-account).

## Release configuration

- Restrict the `release` and `release-promotion` GitHub Actions environments to `master`. Set `PAPYRUS_APP_ID` and secret `PAPYRUS_APP_PRIVATE_KEY` in `release-promotion`. Limit the release-author App installation to this repository. Preparation requests contents and pull requests write access.
- Set the signing, APT, endpoint, web SSH and Play settings in `release`. See [client distribution](docs/RELEASING.md) for variable names and provisioning.
- Grant this repository Actions write access to `ghcr.io/papyrusreader/server`. Configure `SERVER_SSH_HOST` (`user@host`), verified `SERVER_SSH_KNOWN_HOSTS` and secret `SERVER_DEPLOY_KEY` in `release`. The host needs the reviewed forced-command release job and the off-host backup-and-restore hook. Follow the [host installation instructions](server/deploy/README.md#unattended-release-job).
