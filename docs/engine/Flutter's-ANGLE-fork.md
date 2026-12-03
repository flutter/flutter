# Flutter's ANGLE fork

Flutter's engine depends on [ANGLE](https://chromium.googlesource.com/angle/angle)
for the Windows embedder and tests. Flutter maintains a hosted mirror and patch
branches of ANGLE on Git-on-Borg.

## Repositories

* **Flutter ANGLE repository:**
  <https://flutter.googlesource.com/third_party/angle>
* **Code review (Gerrit):**
  <https://flutter-review.googlesource.com/q/project:third_party/angle>
* **Upstream ANGLE:**
  <https://chromium.googlesource.com/angle/angle>
  (code review at <https://chromium-review.googlesource.com>; GitHub mirror at
  <https://github.com/google/angle>)
* **Flutter dependency pin:**
  `engine/src/flutter/third_party/angle` in [`DEPS`](../../DEPS)

## Branch structure

`flutter.googlesource.com/third_party/angle` serves as both an upstream mirror
and a home for Flutter-specific patch branches:

* **`main` (`refs/heads/main`):** Continuously mirrors upstream ANGLE. Do
  **not** land Flutter-only patches on `main`. Changes that belong upstream
  should be submitted to upstream ANGLE and then rolled into Flutter.
* **`flutter-<short-upstream-sha>` branches:** Named branches cut from specific
  upstream ANGLE commits (for example, `flutter-d58722eb` branched from upstream
  commit `d58722eb...`), carrying Flutter-only patches on top.

Whenever Flutter needs patches, keep them as minimal as possible and upstream
them when feasible.

## Permissions and access

`third_party/angle` inherits its Gerrit access controls from `Public-Projects`:

* **Read (`refs/*`):** Public (`Anonymous Users` and `Registered Users`).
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

If your change is generally useful to ANGLE, submit it upstream at
<https://chromium-review.googlesource.com>. Once merged upstream, it will
automatically mirror into `refs/heads/main` on
`flutter.googlesource.com/third_party/angle`, and you can pick it up by
[rolling ANGLE](#rolling-angle-to-a-newer-upstream-commit).

### Pushing a Flutter-only patch to the active branch

Changes to `flutter.googlesource.com/third_party/angle` go through Gerrit code
review rather than direct pushes to `refs/heads/*`:

1. Find the currently pinned ANGLE commit in [`DEPS`](../../DEPS) (under
   `engine/src/flutter/third_party/angle`) and locate the corresponding active
   `flutter-<short-upstream-sha>` branch in
   <https://flutter.googlesource.com/third_party/angle/+refs>.

2. Clone the repository (or work inside `engine/src/flutter/third_party/angle`
   after `gclient sync`) and check out the active branch:

   ```sh
   git clone https://flutter.googlesource.com/third_party/angle
   cd angle
   git checkout flutter-<short-upstream-sha>
   ```

3. Commit your changes and upload the patch:
   `git push origin HEAD:refs/for/flutter-<short-upstream-sha>`.

4. Land the patch on Gerrit.

5. Open a pull request in `flutter/flutter` updating the commit SHA for
   `engine/src/flutter/third_party/angle` in [`DEPS`](../../DEPS).

### Rolling ANGLE to a newer upstream commit

1. Pick a target upstream commit `<short-upstream-sha>` from `refs/heads/main` in
   <https://flutter.googlesource.com/third_party/angle/+log/refs/heads/main>.

2. Create a new branch named `flutter-<short-upstream-sha>` pointing at
   `<short-upstream-sha>`.

3. Port the Flutter-specific patches from the previous `flutter-*` branch onto
   the new `flutter-<short-upstream-sha>` branch, dropping any patches that are
   no longer needed upstream.

4. Upload your branch: `git push origin HEAD:refs/for/flutter-<short-upstream-sha>`.

5. Land the patches through Gerrit.

6. In `flutter/flutter`, update the commit SHA for
   `engine/src/flutter/third_party/angle` in [`DEPS`](../../DEPS) and run
   `gclient sync`.

7. Open a PR on `flutter/flutter`.
