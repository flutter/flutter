# Flavor-specific web resources

`flutter build web --flavor <name>` and `flutter run -d chrome --flavor <name>`
select resource overrides from `web/flavors/<name>/`. The same selection applies
when running with `-d web-server`.

For each resource path, a file in the selected flavor directory overrides the
shared file under `web/`. Shared files remain available when there is no override,
and files that exist only in the selected flavor directory are included. A
missing flavor directory falls back to shared resources. The shared
`web/index.html` is still required to identify a web-enabled project.

Flavor-specific `index.html` and `flutter_bootstrap.js` receive the same template
processing as their shared equivalents. The flavor also selects assets declared
with `flavors` in `pubspec.yaml`.

## Compatibility and migration

This convention reserves `web/flavors/` for source overrides. Its directory tree
is excluded from the build output and cannot be accessed directly through the
development server, including when `--flavor` is omitted. Client-side routes under
`/flavors/` still receive the normal index-page fallback. A selected override may
itself contain a public `flavors/` subdirectory.

An existing project that uses `web/flavors/` as an ordinary public resource
directory must move those resources to another directory and update references
to their URLs. A project that uses custom scripts to select files from that
directory can migrate to `--flavor`, with paths inside each flavor directory
becoming paths relative to the application root.

The reservation of this previously unrestricted directory requires web-team
agreement before this change lands. This note describes the proposed convention;
it does not record that agreement or announce a release version.

## Invalid flavor names

A flavor must be a nonempty directory name other than `.` or `..`, without path
separators, colons, or control characters. Invalid names produce a tool error
instead of silently falling back to shared resources. For example:

```text
Invalid web flavor "../staging". Use a single directory name without path separators, colons, or control characters.
```
