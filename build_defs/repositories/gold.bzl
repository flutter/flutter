# Copyright 2013 The Flutter Authors. All rights reserved.
# Use of this source code is governed by a BSD-style license that can be
# found in the LICENSE file.

"""`gold_expectations` and `web_ui_gold`: what Flutter Gold accepts, fetched for the golden tests.

A golden test of the framework renders an image and asks whether it is one
Flutter Gold (https://flutter-gold.skia.org) holds as correct for that test.
Outside Bazel the test asks Gold itself: `flutter test` on a developer's
machine requests a baseline image for every comparison, and the bots upload
every image with `goldctl`, which passes one whose digest is among the
test's positive digests. A test under Bazel has no network.

This repository is Gold's answer fetched beforehand: `expectations.json`,
the response of Gold's `/json/v2/expectations` -- every test's digests with
their triage status (1.3 MB for 4,200 tests in November 2026). flutter_test
(build_defs/dart/flutter_test.bzl) hands each test that compares goldens the
part for its own tests, and flutter_goldens' FlutterOfflineFileComparator
decides as `goldctl` does: an image passes when its digest is positive for
its test. A digest is the MD5 of the image's pixels, so the images
themselves are not needed to decide.

What Gold accepts changes whenever someone triages an image, and it is the
state of the head of the repository's main branch: there is no version of
it to pin. So the fetch is not reproducible, and is made again

- when HEAD moves (a pull brings tests whose new images have been triaged
  since; a snapshot older than the checkout fails them);
- when FLUTTER_GOLD_REFRESH (`--repo_env`) changes, to any other value;
- after `bazel clean --expunge` or `bazel fetch --force`.

For a pull request's run, FLUTTER_GOLD_CHANGELIST (`--repo_env`) is the pull
request's number: Gold then answers with the main branch's expectations and
the triage done on that pull request, so that an image accepted there passes
when the run is made again. dev/bots/bazel.dart sets it in a LUCI presubmit,
where the images Gold does not accept are sent to Gold for that triage.

Without the network the file holds no test, and a comparison then passes
with a note, which is what the tests did under Bazel before there was this.

The web engine's tests (lib/web_ui, run by felt) need more than digests.
felt compares a screenshot's pixels with a baseline image under a
tolerance, and the baseline is the latest positive image of the
screenshot's trace: its name with the keys of its suite -- the browser, the
renderer, the CanvasKit variant (felt_config.bzl's `gold_keys`). Outside
Bazel felt asks Gold for that digest and that image at each comparison and
keeps them in a cache of its own. Here they are that cache fetched
beforehand, a repository for each set of keys, so that a suite fetches its
own baselines and no other's:

- `@web_ui_gold`, the index: for each set of keys the screenshots Gold
  lists under them (one request a set), each with its trace and with the
  digests `expectations.json` holds as positive for its name
  (web_ui_gold.py). It is made again when HEAD moves, when the expectations
  change and on FLUTTER_GOLD_REFRESH, which costs a second.
- `@web_ui_gold_<set>`, the baselines: the latest positive digest of each
  trace of the set's index (one request a trace: the request felt makes)
  and the images, laid out as felt's cache -- `baselines/<trace>.digest`
  and `baselines/<digest>.png` -- with `names.txt`, the names that have
  one. Gold answers five such requests a second, so a set of 270 traces
  is close to a minute; it is fetched again when its index changes -- a
  screenshot comes or goes, or what Gold accepts for one of its names
  changes -- and on FLUTTER_GOLD_REFRESH, not at every move of HEAD. A
  trace whose latest positive image becomes another one Gold already
  accepted for the name leaves the index as it was: FLUTTER_GOLD_REFRESH
  fetches again then.

`@web_ui_gold//:<set>` is the set's baselines; web_ui_test
(build_defs/web/web_ui_tests.bzl) takes them, and felt compares offline over
them (build_defs/web/felt_test_run.sh). A set that could not be fetched
whole holds nothing, with a note, and its suites' comparisons then compare
nothing, until the next move of HEAD, which fetches it again.
"""

load("//engine/src/flutter/lib/web_ui:felt_config.bzl", "FELT_CONFIG")

_EXPECTATIONS = "expectations.json"

# The response for no test, in Gold's shape.
_NO_EXPECTATIONS = '{"primary": {}}\n'

def _watch_head(rctx):
    """Re-runs the rule when the checkout's HEAD moves, where it is a git checkout."""
    root = str(rctx.path(Label("//:MODULE.bazel")).dirname)
    git = rctx.which("git")
    if git == None:
        return
    directories = rctx.execute([git, "-C", root, "rev-parse", "--absolute-git-dir", "--path-format=absolute", "--git-common-dir"])
    if directories.return_code != 0:
        return
    git_dir, common_dir = [rctx.path(line) for line in directories.stdout.strip().splitlines()]
    head = git_dir.get_child("HEAD")
    rctx.watch(head)
    content = rctx.read(head).strip()
    if content.startswith("ref: "):
        rctx.watch(rctx.path(str(common_dir) + "/" + content[len("ref: "):]))
    rctx.watch(common_dir.get_child("packed-refs"))

def _gold_expectations_impl(rctx):
    rctx.getenv("FLUTTER_GOLD_REFRESH")
    _watch_head(rctx)
    url = rctx.attr.url
    changelist = rctx.getenv("FLUTTER_GOLD_CHANGELIST")
    if changelist:
        if not changelist.isdigit():
            fail("FLUTTER_GOLD_CHANGELIST is a pull request's number, not %r" % changelist)
        url = "%s?issue=%s&crs=github" % (url, changelist)
    result = rctx.download(
        url = url,
        output = _EXPECTATIONS,
        allow_fail = True,
    )
    if not result.success:
        # Noted, since the golden comparisons then compare nothing.
        print("gold_expectations: %s could not be fetched; the golden tests will compare nothing." % url)  # buildifier: disable=print
        rctx.file(_EXPECTATIONS, _NO_EXPECTATIONS)
    rctx.file("BUILD.bazel", """\
# What Flutter Gold accepts for each golden test, as fetched
# (build_defs/repositories/gold.bzl).
exports_files(["{file}"])
""".format(file = _EXPECTATIONS))
    rctx.file("REPO.bazel", "")

gold_expectations = repository_rule(
    implementation = _gold_expectations_impl,
    doc = "Flutter Gold's expectations (the triage status of every test's digests), fetched for the " +
          "golden tests to compare with: expectations.json.",
    attrs = {
        "url": attr.string(
            default = "https://flutter-gold.skia.org/json/v2/expectations",
            doc = "Where Gold serves its expectations.",
        ),
    },
)

_GOLD = "https://flutter-gold.skia.org"

# More names than a set of keys has screenshots (270 in December 2026):
# Gold's list comes in pages, and web_ui_gold.py refuses a page that is not
# the whole list.
_LIST_PAGE = 100000

# Requests to Gold under way at once. Gold answers a client's trace requests
# at five a second and holds the others back, so more at once gains nothing
# and each waits longer.
_AT_ONCE = 4

def web_ui_gold_set(keys):
    """The name of a set of Gold keys, as a repository's and a target's name.

    The keys' values in the keys' order, a key that only says `true` by its
    own name: {"Browser": "chrome", "CanvasKitVariant": "chromium",
    "Platform": "linux", "Renderer": "skwasm", "Wasm": "true"} is
    `chrome-chromium-linux-skwasm-wasm`.

    Args:
      keys: the keys felt gives its Skia Gold client for a suite (felt_config.bzl's `gold_keys`).

    Returns:
      The set's name.
    """
    return "-".join([key.lower() if keys[key] == "true" else keys[key] for key in sorted(keys)])

def _web_ui_gold_impl(rctx):
    rctx.getenv("FLUTTER_GOLD_REFRESH")
    _watch_head(rctx)
    sets = {name: json.decode(keys) for name, keys in rctx.attr.sets.items()}
    expectations = rctx.path(rctx.attr.expectations)
    rctx.watch(expectations)

    # Gold's list of the screenshots that have a trace under each set's
    # keys, ignored traces among them (felt asks for a trace whether or not
    # Gold ignores it).
    lists = {}
    for name, keys in sets.items():
        for key, value in keys.items():
            if not (key + value).replace("_", "").replace("-", "").replace(".", "").isalnum():
                fail("web_ui_gold: the key %s=%s of %s does not go into a URL as it is" % (key, value, name))
        lists[name] = rctx.download(
            url = "%s/json/v2/list?corpus=flutter&at_head_only=true&include_ignored_traces=true&page_size=%d&trace_values=%s" % (
                rctx.attr.gold,
                _LIST_PAGE,
                "%26".join(["%s%%3D%s" % (key, keys[key]) for key in sorted(keys)]),
            ),
            output = "list/%s.json" % name,
            allow_fail = True,
            block = False,
        )
    reached = True
    for name in sets:
        if not lists[name].wait().success:
            reached = False
    if reached:
        arguments = [rctx.path(rctx.attr._python), rctx.path(rctx.attr._index), expectations]
        for name, keys in sets.items():
            arguments += [json.encode(keys), "list/%s.json" % name, "%s.json" % name]
        result = rctx.execute(arguments)
        if result.return_code != 0:
            fail("web_ui_gold: %s\n%s" % (result.stdout, result.stderr))
    else:
        # Noted, since the web engine's screenshots are then compared with nothing.
        print("web_ui_gold: %s did not list the web engine's goldens; its screenshots will be compared with nothing." % rctx.attr.gold)  # buildifier: disable=print
        for name, keys in sets.items():
            rctx.file("%s.json" % name, json.encode_indent({"keys": keys, "traces": []}, indent = " ") + "\n")
    rctx.delete("list")
    rctx.file("BUILD.bazel", """\
# The web engine's goldens in Flutter Gold by set of keys
# (build_defs/repositories/gold.bzl): each set's index, `<set>.json`, and
# its baselines as fetched, `<set>`.
exports_files({indexes})
{baselines}""".format(
        indexes = json.encode(["%s.json" % name for name in sorted(sets)]),
        baselines = "".join([
            """
alias(
    name = "{name}",
    actual = "@web_ui_gold_{name}//:baselines",
    visibility = ["//visibility:public"],
)
""".format(name = name)
            for name in sorted(sets)
        ]),
    ))
    rctx.file("REPO.bazel", "")

web_ui_gold = repository_rule(
    implementation = _web_ui_gold_impl,
    doc = "The web engine's goldens in Flutter Gold by set of keys: `<set>.json`, the screenshots Gold " +
          "lists under the set's keys with their traces and their names' positive digests, and `<set>`, " +
          "the set's baselines (web_ui_gold_baselines).",
    attrs = {
        "sets": attr.string_dict(
            mandatory = True,
            doc = "The sets of keys by name (web_ui_gold_set), each as JSON: the keys felt gives its Skia " +
                  "Gold client for the suites of the set.",
        ),
        "expectations": attr.label(
            default = "@gold_expectations//:expectations.json",
            doc = "Gold's expectations (gold_expectations).",
        ),
        "gold": attr.string(default = _GOLD, doc = "Where Gold is served."),
        "_index": attr.label(default = "//build_defs/repositories:web_ui_gold.py"),
        "_python": attr.label(default = "@cpython3//:bin/python3"),
    },
)

def _fetch(rctx, items, url, output, what):
    """Downloads url(item) to output(item) for each item, `_AT_ONCE` at a time; the items that failed."""
    failed = []
    for start in range(0, len(items), _AT_ONCE):
        rctx.report_progress("%s (%d of %d)" % (what, start, len(items)))
        downloads = [
            (item, rctx.download(url = url(item), output = output(item), allow_fail = True, block = False))
            for item in items[start:start + _AT_ONCE]
        ]
        for item, download in downloads:
            if not download.wait().success:
                failed.append(item)
        if failed:
            break
    return failed

def _web_ui_gold_baselines_impl(rctx):
    rctx.getenv("FLUTTER_GOLD_REFRESH")
    index = json.decode(rctx.read(rctx.attr.index))
    traces = {trace["trace"]: trace["name"] for trace in index["traces"]}
    gold = rctx.attr.gold

    # Each trace's latest positive digest, as felt asks for it
    # (SkiaGoldClient.getExpectationForTest); a trace that has none yet
    # answers with an empty one, and has no baseline.
    failed = _fetch(
        rctx,
        list(traces),
        lambda trace: "%s/json/v2/latestpositivedigest/%s" % (gold, trace),
        lambda trace: "latest/%s.json" % trace,
        "Flutter Gold: the baselines' digests",
    )
    digests = {}
    for trace in ([] if failed else traces):
        answer = json.decode(rctx.read("latest/%s.json" % trace, watch = "no"), default = None)
        if type(answer) != "dict":
            failed.append(trace)
            break
        if answer.get("digest"):
            digests[trace] = answer["digest"]

    # The images (SkiaGoldClient.getImageBytes), one for each digest.
    if not failed:
        failed = _fetch(
            rctx,
            sorted({digest: None for digest in digests.values()}),
            lambda digest: "%s/img/images/%s.png" % (gold, digest),
            lambda digest: "baselines/%s.png" % digest,
            "Flutter Gold: the baseline images",
        )
    rctx.delete("latest")
    if failed:
        # Noted, and nothing kept: with a part of the baselines a part of
        # the screenshots would be compared and nobody told which. The next
        # move of HEAD tries again, as it does for the expectations: an
        # index that stays as it is would otherwise leave this as it is.
        print("web_ui_gold_baselines: Flutter Gold did not answer for %s (%s); the screenshots under these keys will be compared with nothing." % (failed[0], json.encode(index["keys"])))  # buildifier: disable=print
        _watch_head(rctx)
        rctx.delete("baselines")
        digests = {}
    for trace, digest in digests.items():
        rctx.file("baselines/%s.digest" % trace, digest)
    rctx.file("names.txt", "".join([traces[trace] + "\n" for trace in sorted(digests, key = lambda trace: traces[trace])]))
    rctx.file("BUILD.bazel", """\
# The baselines of the web engine's screenshots under one set of keys, as
# fetched from Flutter Gold (build_defs/repositories/gold.bzl): felt's cache
# of them, and the names that have one.
filegroup(
    name = "baselines",
    srcs = glob(
        ["baselines/**"],
        allow_empty = True,
    ) + ["names.txt"],
    visibility = ["//visibility:public"],
)
""")
    rctx.file("REPO.bazel", "")

web_ui_gold_baselines = repository_rule(
    implementation = _web_ui_gold_baselines_impl,
    doc = "The baselines of the web engine's screenshots under one set of keys, as felt keeps them in its " +
          "cache: `baselines/<trace>.digest`, the trace's latest positive digest in Flutter Gold, and " +
          "`baselines/<digest>.png`, the image; `names.txt`, the names that have one.",
    attrs = {
        "index": attr.label(mandatory = True, doc = "The set's index (web_ui_gold's `<set>.json`)."),
        "gold": attr.string(default = _GOLD, doc = "Where Gold is served."),
    },
)

def _gold_impl(mctx):
    gold_expectations(name = "gold_expectations")

    # The web engine's baselines: a repository for each set of keys among
    # felt's suites, and the index of them all.
    sets = {}
    for suite, spec in FELT_CONFIG["test_suites"].items():
        keys = spec.get("gold_keys")
        if keys == None:
            continue
        name = web_ui_gold_set(keys)
        if sets.setdefault(name, keys) != keys:
            fail("gold: the keys of %s and another suite's differ and are both named %s" % (suite, name))
    web_ui_gold(
        name = "web_ui_gold",
        sets = {name: json.encode(keys) for name, keys in sets.items()},
    )
    for name in sets:
        web_ui_gold_baselines(
            name = "web_ui_gold_" + name,
            index = "@web_ui_gold//:%s.json" % name,
        )

    # The definitions are the same everywhere (what is fetched is not), so
    # nothing needs recording in MODULE.bazel.lock.
    root = mctx.modules[0] if mctx.modules else None
    if root != None and root.is_root and root.name == "flutter":
        return mctx.extension_metadata(
            root_module_direct_deps = ["gold_expectations", "web_ui_gold"],
            root_module_direct_dev_deps = [],
            reproducible = True,
        )
    return mctx.extension_metadata(reproducible = True)

gold = module_extension(
    implementation = _gold_impl,
    doc = "Flutter Gold's expectations as a repository (@gold_expectations), and the web engine's " +
          "baselines by set of keys (@web_ui_gold).",
)
