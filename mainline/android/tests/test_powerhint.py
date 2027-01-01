"""Host tests for the power HAL's powerhint.json (doha_android#1093)."""
import json
import os
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
CONF = os.path.join(HERE, "..", "device", "motorola", "amogus_doha_mainline",
                    "rootdir", "power", "powerhint.json")


class PowerHint(unittest.TestCase):
    def setUp(self):
        with open(CONF) as f:
            self.conf = json.load(f)
        self.nodes = {n["Name"]: n for n in self.conf["Nodes"]}

    def default(self, name):
        """What libperfmgr writes without a hint: the last value unless told."""
        node = self.nodes[name]
        return node["Values"][node.get("DefaultIndex", len(node["Values"]) - 1)]

    def test_actions_name_a_node_and_one_of_its_values(self):
        for a in self.conf["Actions"]:
            self.assertIn(a["Node"], self.nodes, a)
            self.assertIn(a["Value"], self.nodes[a["Node"]]["Values"], a)

    def test_limits_are_open_without_a_hint(self):
        # The regular build has no default for GPUMaxFreq, so its GPU stays at
        # 320 MHz outside a hint.
        for name, want in (("CPULittleClusterMinFreq", "300000"),
                           ("CPUBigClusterMinFreq", "300000"),
                           ("CPULittleClusterMaxFreq", "9999999"),
                           ("CPUBigClusterMaxFreq", "9999999"),
                           ("GPUMinFreq", "320000000"),
                           ("GPUMaxFreq", "950000000")):
            self.assertEqual(self.default(name), want, name)

    def test_every_boost_is_reset_when_the_hal_starts(self):
        # A HAL that died in a hint must not leave a minimum behind
        for name, n in self.nodes.items():
            if n.get("Type") == "Property" or n.get("HoldFd"):
                continue
            self.assertTrue(n.get("ResetOnInit"), name)

    def test_no_downstream_nodes(self):
        for n in self.nodes.values():
            for bad in ("kgsl", "stune", "soc:qcom", "sched_boost", "/sys/class/sensors"):
                self.assertNotIn(bad, n["Path"])

    def test_the_boosted_group_gets_the_app_on_screen(self):
        # API level 28's own profiles join schedtune groups, which mainline lacks
        with open(os.path.join(os.path.dirname(CONF), "..", "task_profiles.json")) as f:
            prof = {p["Name"]: p["Actions"] for p in json.load(f)["Profiles"]}
        self.assertEqual(prof["MaxPerformance"],
                         [{"Name": "JoinCgroup", "Params": {"Controller": "cpu", "Path": "top-app"}}])
        self.assertEqual(self.nodes["TAUclampMin"]["Path"], "/dev/cpuctl/top-app/cpu.uclamp.min")


if __name__ == "__main__":
    unittest.main()
