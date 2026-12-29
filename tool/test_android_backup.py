"""Regression tests for the Android backup policy checker."""

from copy import deepcopy
import unittest
import xml.etree.ElementTree as ET

from check_android_backup import MAIN, RULES, check_rules, packaged_policy


class AndroidBackupPolicyTest(unittest.TestCase):
    def test_requires_each_exclusion_in_each_section(self):
        policy = ET.parse(MAIN / RULES).getroot()
        check_rules(policy)
        for section_index, section in enumerate(policy):
            for index, rule in enumerate(section):
                for change in ("remove", "duplicate", "include", "path"):
                    with self.subTest(section=section.tag, domain=rule.get("domain"), change=change):
                        edited = deepcopy(policy)
                        parent = edited[section_index]
                        if change == "remove":
                            del parent[index]
                        elif change == "duplicate":
                            parent.append(deepcopy(parent[index]))
                        elif change == "include":
                            parent[index].tag = "include"
                        else:
                            parent[index].set("path", "partial")
                        with self.assertRaises(SystemExit):
                            check_rules(edited)

    def test_debug_and_shortened_release_resource_paths(self):
        for path in (RULES, "res/4j.xml"):
            dump = (
                "    resource 0x7f130001 xml/data_extraction_rules\n"
                f"      () (file) {path} type=XML\n"
                "    resource 0x7f130002 xml/filepaths\n"
                "      () (file) res/oS.xml type=XML\n"
            )
            self.assertEqual(packaged_policy(dump), ("@ref/0x7f130001", path))

    def test_rejects_missing_duplicate_or_qualified_resources(self):
        header = "    resource 0x7f130001 xml/data_extraction_rules\n"
        default = "      () (file) res/4j.xml type=XML\n"
        variant = "      (v31) (file) res/ab.xml type=XML\n"
        for dump in ("", header + variant, header + default + variant, (header + default) * 2):
            with self.subTest(dump=dump), self.assertRaises(SystemExit):
                packaged_policy(dump)
