#!/usr/bin/env python3
# Copyright 2013 The Flutter Authors. All rights reserved.
# Use of this source code is governed by a BSD-style license that can be
# found in the LICENSE file.

"""The web engine's goldens in Flutter Gold, by set of keys: gold.bzl's index.

felt names a screenshot's trace in Gold by the keys of its suite (the
browser, the renderer, the CanvasKit variant, ...) and the screenshot's name,
and asks Gold for the trace's latest positive image to compare with. For
each set of keys this writes what the build asks Gold the same question by:
the screenshots Gold lists under those keys, each with its trace and with
the digests Gold holds as positive for its name.

  web_ui_gold.py <expectations> (<keys> <list> <output>)...

    expectations: Gold's /json/v2/expectations (gold.bzl's gold_expectations).
    keys:         a set's keys, as JSON (felt_config.bzl's gold_keys).
    list:         Gold's /json/v2/list for those keys: the names that have a
                  trace under them.
    output:       the set's index, JSON: its keys, and its traces sorted by
                  name, each a name, a trace and the name's positive digests.

An index changes when a screenshot comes or goes under its keys, or when
what Gold accepts for one of its names changes, and not otherwise: that is
when gold.bzl fetches the set's baselines again.
"""

import hashlib
import json
import sys

# What SkiaGoldClient makes of every trace besides the suite's keys and the
# screenshot's name (testing/skia_gold_client's _getKeys and getTraceID).
_CLIENT_KEYS = {"CI": "luci"}
_SOURCE_TYPE = "flutter"


def trace_id(keys, name):
    """The trace of the screenshot `name` under `keys`, as felt asks Gold for it.

    SkiaGoldClient.getTraceID: the MD5 of the trace's keys -- the client's,
    the suite's, the name and the source type -- as JSON, sorted, with no
    space.
    """
    trace = dict(_CLIENT_KEYS)
    trace.update(keys)
    trace["name"] = name
    trace["source_type"] = _SOURCE_TYPE
    text = json.dumps(trace, sort_keys=True, separators=(",", ":"), ensure_ascii=False)
    return hashlib.md5(text.encode("utf-8")).hexdigest()


def index(keys, listed, expectations):
    """A set's index from Gold's list for its keys and Gold's expectations."""
    tests = listed.get("tests") or []
    total = listed.get("total", len(tests))
    if total != len(tests):
        raise ValueError(
            "Gold lists %d of %d names: the page is too small" % (len(tests), total)
        )
    names = sorted({test["grouping"]["name"] for test in tests})
    return {
        "keys": keys,
        "traces": [
            {
                "name": name,
                "positive": sorted(
                    digest
                    for digest, label in expectations.get(name, {}).items()
                    if label == "positive"
                ),
                "trace": trace_id(keys, name),
            }
            for name in names
        ],
    }


def main(arguments):
    if len(arguments) < 1 or (len(arguments) - 1) % 3 != 0:
        sys.exit(__doc__)
    with open(arguments[0], encoding="utf-8") as file:
        expectations = json.load(file).get("primary") or {}
    for offset in range(1, len(arguments), 3):
        keys = json.loads(arguments[offset])
        try:
            with open(arguments[offset + 1], encoding="utf-8") as file:
                listed = json.load(file)
            result = index(keys, listed, expectations)
        except (AttributeError, KeyError, TypeError, ValueError) as error:
            sys.exit("web_ui_gold.py: %s: %s" % (arguments[offset + 1], error))
        with open(arguments[offset + 2], "w", encoding="utf-8") as file:
            json.dump(result, file, indent=1, sort_keys=True)
            file.write("\n")


if __name__ == "__main__":
    main(sys.argv[1:])
