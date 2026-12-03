# Flutter's third-party forks

Flutter's engine depends on third-party libraries hosted as mirrors on
Git-on-Borg (`flutter.googlesource.com/third_party/*`). For some dependencies
(e.g. ANGLE), Flutter also maintains local patch branches on top of upstream
commits.

## Repositories

* **Flutter mirrors and forks:**
  `https://flutter.googlesource.com/third_party/<repo>`
* **Code review (Gerrit):**
  `https://flutter-review.googlesource.com/q/project:third_party/<repo>`
* **Upstream repositories and pinned commits:**
  Listed in [`DEPS`](../../DEPS) under `upstream_<repo>` and
  `engine/src/flutter/third_party/<repo>`

## Branch structure

Forked `third_party/*` repositories serve as both upstream mirrors and homes for
Flutter-specific patch branches:

* **Upstream mirror branches (`main` or `upstream/*`):** Continuously mirror the
  upstream repository. Do **not** land Flutter-only patches on these branches.
  Changes that belong upstream should be submitted to the upstream repository
  and then rolled into Flutter.
* **Flutter patch branches (`flutter-<upstream-short-sha>`,
  `flutter_<upstream-version>`, or `flutter`):** Branches cut from a specific
  upstream commit or release tag with Flutter-only patches on top.

Whenever Flutter needs local patches, keep them as minimal as possible and
upstream them when feasible.

## Permissions and access

Forked `third_party/*` repositories inherit their baseline Gerrit access
controls from `Public-Projects`:

* **Read (`refs/*`):** Anyone.
* **Upload CLs for review (`push` to `refs/for/refs/heads/*`):** Any
  `Registered User` signed into <https://flutter-review.googlesource.com>.
* **Approve (`Code-Review+2`), submit/merge, and create branches
  (`refs/heads/*`):** Restricted to members of the Flutter Git-on-Borg host
  ACLs.

If you need review, submit, or branch-creation permissions on
`flutter.googlesource.com`, ask in `#hackers-infra` on
[Discord](../contributing/Chat.md). See
[Contributor access](../contributing/Contributor-access.md#access-to-luci-recipes-and-configuration-repositories)
for details on how Googlers grant GoB host ACL access via `gob-ctl`.

## Making changes

### Prefer upstreaming general fixes and features

If your change is generally useful to the dependency, submit it to the upstream
repository (see `upstream_<repo>` in [`DEPS`](../../DEPS)). Once merged
upstream, it will mirror into `flutter.googlesource.com/third_party/<repo>`, and
you can pick it up by [rolling the fork](#rolling-a-fork-to-a-newer-upstream-commit).

### Pushing a Flutter-only patch to the active branch

Changes to `flutter.googlesource.com/third_party/<repo>` go through Gerrit code
review:

1. Find the currently pinned commit in [`DEPS`](../../DEPS) (under
   `engine/src/flutter/third_party/<repo>`) and locate the corresponding active
   `<flutter-branch>` at
   `https://flutter.googlesource.com/third_party/<repo>/+refs`.

2. Clone the repository (or work inside `engine/src/flutter/third_party/<repo>`
   after `gclient sync`) and check out the active branch:

   ```sh
   git clone https://flutter.googlesource.com/third_party/<repo>
   cd <repo>
   git checkout <flutter-branch>
   ```

3. Commit your changes and upload the patch for review:
   `git push origin HEAD:refs/for/<flutter-branch>`.

4. Land the patch on Gerrit.

5. Open a pull request in `flutter/flutter` updating the commit SHA for
   `engine/src/flutter/third_party/<repo>` in [`DEPS`](../../DEPS).

### Rolling a fork to a newer upstream commit

1. Pick a target upstream commit `<upstream-sha>` (or release tag) from the
   upstream mirror branch (`main` or `upstream/*`) of
   `https://flutter.googlesource.com/third_party/<repo>`.

2. Create a new Flutter branch (for example, `flutter-<upstream-short-sha>` or
   `flutter_<upstream-version>`) pointing at `<upstream-sha>`.

3. Port the Flutter-specific patches from the previous Flutter branch onto the
   new `<flutter-branch>`, dropping any patches that are no longer needed
   upstream.

4. Upload the patches for review:
   `git push origin HEAD:refs/for/<flutter-branch>`.

5. Land the patches through Gerrit.

6. In `flutter/flutter`, update the commit SHA for
   `engine/src/flutter/third_party/<repo>` in [`DEPS`](../../DEPS) and run
   `gclient sync`.

7. Open a PR on `flutter/flutter`.
