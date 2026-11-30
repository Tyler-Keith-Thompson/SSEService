"""Tests of tools/docc.bzl's Apple platform symbol graphs: what they add to a module's archive."""

import os
import unittest

RUNFILES = os.getcwd()
FIXTURE = os.path.join(RUNFILES, "tools", "docc_platforms")
WITH_IOS = os.path.join(FIXTURE, "PlatformOnly.doccarchive", "data", "documentation", "platformonly")
HOST_ONLY = os.path.join(FIXTURE, "PlatformOnlyHost.doccarchive", "data", "documentation", "platformonlyhost")


class PlatformSymbolGraphTests(unittest.TestCase):
    def test_a_type_only_uikit_platforms_have_gets_a_page_from_the_ios_symbol_graph(self):
        page = os.path.join(WITH_IOS, "uikitonly.json")

        actual = os.path.isfile(page)

        self.assertTrue(actual, f"no page at {page}")

    def test_the_host_symbol_graph_alone_gives_the_uikit_type_no_page(self):
        page = os.path.join(HOST_ONLY, "uikitonly.json")

        actual = os.path.exists(page)

        self.assertFalse(actual, f"a page at {page}, so the archive with the iOS graph proves nothing")

    def test_a_type_every_platform_has_gets_one_page_with_the_ios_symbol_graph(self):
        expected = ["everywhere", "everywhere.json"]

        actual = sorted(name for name in os.listdir(WITH_IOS) if name.startswith("everywhere"))

        self.assertEqual(actual, expected)


if __name__ == "__main__":
    unittest.main()
