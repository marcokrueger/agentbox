# Agentbox backlog

## Local folders for large or confidential jobs

Run a job on files already on the host without cloning a repository, uploading
data to GitHub or copying the entire dataset into the VM disk. For example,
process a large video in the VM and collect the resulting clips on the host.

See [setup and live validation](README.md#offline-jobs-with-local-folders).

```bash
agentbox new video-job --no-clone --autostart no \
  --input /data/jobs/video/input --output /data/jobs/video/output --offline
```

- [x] Verify directory sharing and offline operation with the installed
  microsandbox version, including access by the unprivileged guest user.
- [x] Let the host operator explicitly select a dedicated input directory.
  Mount it read-only at /mnt/input. Offer a separate empty, quota-limited
  output directory at /mnt/output. Never mount a whole home or /data.
- [x] Restrict mounts to approved job directories. Reject symlink escapes,
  overlapping paths and missing mounts. Avoid broadening permissions on
  unrelated data. Check the same restrictions again on every start.
- [x] For confidential jobs, require offline mode by default and fail closed
  if isolation cannot be enforced. Test public internet, DNS and private
  network isolation. Keep remote AI clients and cloud tools away from the
  data, including tools on the laptop that can forward file contents over SSH.
  Use local processing tools or local models for sensitive material.
- [x] Support the same choices in the menu. Show mounted paths, access modes
  and network policy in info. Keep host data outside Git and VM backups.
  Document that guest logs, scratch files and snapshots may still hold copies.
- [x] Run `tests/validate-folders` with synthetic data on the host. Verify input
  writes and sibling access fail, restarting with a replacement dataset is
  refused and host files survive VM deletion. Agentbox blocks backups for
  local jobs, so there is no supported snapshot restore path for these jobs.

## Ubuntu package maintenance — low priority, deferred

Keep updates manual for now. See the README for the current host command.

- [ ] Add host-side commands to list available updates (`agentbox updates`), update one sandbox (`agentbox update NAME`) or update all (`agentbox update --all`).
- [ ] Expose these commands in the management menu and record update successes and failures.
- [ ] Take a snapshot before upgrading and test the rollback procedure.
- [ ] Consider opt-in daily security updates, weekly general upgrades and monthly template refreshes. Preserve each sandbox's running or stopped state.

Refreshing the template affects future sandboxes. Existing sandboxes need their own package updates.
