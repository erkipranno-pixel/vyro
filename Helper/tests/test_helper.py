"""Tests for the helper's pure logic. Run: python3 -I -m unittest discover -s Helper/tests"""
import math
import os
import sys
import unittest

sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))
import vyro_helper as h  # noqa: E402


def device(udid, auth="authenticated", state="available", name="Phone"):
    return {"udid": udid, "name": name, "authState": {"rawCase": auth},
            "connectionState": {"rawCase": state}}


class Trust(unittest.TestCase):
    def test_udids_are_compared_without_dashes_or_case(self):
        self.assertEqual(h.normalize_udid("00008101-001a2b"), "00008101001A2B")
        self.assertEqual(h.trusted_udids({"VYRO_TRUSTED": "aa-bb, CC ,"}), {"AABB", "CC"})
        self.assertEqual(h.trusted_udids({}), set())

    def test_only_paired_reachable_phones_are_usable(self):
        phones = [device("A"), device("B", auth="unpaired"), device("C", state="unavailable"),
                  device("D", state="connected"), {"name": "no id"}]
        self.assertEqual([d["udid"] for d in h.usable_wireless(phones)], ["A", "D"])

    def test_untrusted_phones_are_never_chosen(self):
        mine, others = h.split_by_trust([device("AA-1"), device("BB-2")], {"BB2"})
        self.assertEqual([d["udid"] for d in mine], ["BB-2"])
        self.assertEqual([d["udid"] for d in others], ["AA-1"])
        mine, others = h.split_by_trust([device("AA-1")], set())
        self.assertEqual(mine, [])

    def test_description_is_bounded(self):
        described = h.describe({"udid": "X", "name": "n" * 500})
        self.assertEqual(len(described["name"]), 80)
        self.assertEqual(h.describe({"udid": "X"})["name"], "iPhone")


class Pairing(unittest.TestCase):
    def test_only_the_cabled_phone_can_be_paired(self):
        near, cabled = device("AA-1", auth="unpaired"), device("BB-2", auth="unpaired")
        self.assertIs(h.cabled_phone([near, cabled], ["BB2"]), cabled)
        self.assertIsNone(h.cabled_phone([near], ["BB2"]))
        self.assertIsNone(h.cabled_phone([near, cabled], []))

    def test_never_guesses_between_two_cabled_phones(self):
        phones = [device("A"), device("B")]
        self.assertIsNone(h.cabled_phone(phones, ["A", "B"]))
        self.assertIs(h.cabled_phone(phones, ["A", "B"], "b"), phones[1])
        self.assertIsNone(h.cabled_phone(phones, ["A"], "B"))

    def test_pairing_state(self):
        self.assertTrue(h.is_paired(device("A")))
        self.assertFalse(h.is_paired(device("A", auth="unpaired")))
        self.assertFalse(h.is_paired({"udid": "A"}))


class Validation(unittest.TestCase):
    def test_touch_is_clamped_and_checked(self):
        self.assertEqual(h.validate({"do": "touch", "phase": "down", "x": 2, "y": -1}),
                         {"do": "touch", "phase": "down", "x": 1.0, "y": 0.0, "edge": 0})
        for bad in ({"do": "touch", "phase": "hover", "x": 0, "y": 0},
                    {"do": "touch", "phase": "up", "x": math.nan, "y": 0},
                    {"do": "touch", "phase": "up", "x": 0, "y": 0, "edge": 9}):
            with self.assertRaises(ValueError):
                h.validate(bad)

    def test_other_commands(self):
        self.assertEqual(h.validate({"do": "button", "name": "home", "count": 2})["count"], 2)
        self.assertEqual(h.validate({"do": "mute", "value": 1}), {"do": "mute", "value": True})
        bad = [{"do": "button", "name": "power"}, {"do": "button", "name": "home", "count": 50},
               {"do": "key", "usages": [300]}, {"do": "key", "usages": []}, {"do": "text", "text": 5},
               {"do": "text", "text": "x" * (h.MAX_TEXT + 1)}, {"do": "shell"}, ["touch"]]
        for command in bad:
            with self.assertRaises((ValueError, TypeError)):
                h.validate(command)


class Rotation(unittest.TestCase):
    def test_points_map_onto_the_upright_panel(self):
        self.assertEqual(h.to_panel(0.25, 0.75, 0), (0.25, 0.75))
        self.assertEqual(h.to_panel(0.25, 0.75, 90), (0.75, 0.75))
        self.assertEqual(h.to_panel(0.25, 0.75, -90), (0.25, 0.25))
        self.assertEqual(h.to_panel(1.5, -0.5, 0), (1.0, 0.0))


if __name__ == "__main__":
    unittest.main()
