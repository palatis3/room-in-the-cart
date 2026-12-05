from collections import Counter
import unittest

from select_ios_core_work import fixture_lane_seconds, route_consumers


class JointScheduleTests(unittest.TestCase):
    def test_existing_load_changes_routing_without_changing_test_membership(self):
        rows = [{"shard": "short", "expected_count": 2, "macos_slot": 1},
                {"shard": "long", "expected_count": 9, "macos_slot": 2}]
        weights = [100, 600]
        separate = route_consumers(rows, weights, True)
        first = next(r for r in separate if r["shard"] == "long")
        occupied_lane = (first["provider"].removeprefix("bitrise-"), first["pool_slot"])
        combined = route_consumers(rows, weights, True, {occupied_lane: 2000})
        self.assertEqual([r["shard"] for r in combined], ["long", "short"])
        self.assertNotEqual((combined[0]["provider"].removeprefix("bitrise-"), combined[0]["pool_slot"]), occupied_lane)
        self.assertCountEqual([{key: r[key] for key in rows[0]} for r in combined], rows)
        self.assertEqual([r["shard"] for r in separate], ["long", "short"])
        self.assertCountEqual([{key: r[key] for key in rows[0]} for r in separate], rows)

    def test_real_fixture_estimates_respect_enabled_pools_and_keep_all_shards(self):
        for a3 in (False, True):
            with self.subTest(a3=a3):
                load = fixture_lane_seconds(a3)
                self.assertTrue(all(seconds > 0 for seconds in load.values()))
                self.assertEqual(any(pool == "A3" for pool, _ in load), a3)
                rows = [{"shard": f"ui-{i:02}", "expected_count": i+1} for i in range(11)]
                weights = [2100-i*15 for i in range(10)] + [220]

                def cost(routed):
                    indices = {r["shard"]: w for r, w in zip(rows, weights)}
                    totals = Counter(load)
                    for r in routed:
                        totals[(r["provider"].removeprefix("bitrise-"), r["pool_slot"])] += indices[r["shard"]]
                    return max(totals.values())

                new = route_consumers(rows, weights, a3, load)
                self.assertEqual(len(new), len(rows))
                self.assertLessEqual(cost(new), cost(route_consumers(rows, weights, a3)))
                with self.assertRaises(ValueError):
                    route_consumers(rows, weights, a3, {("nonexistent", 0): 240})


if __name__ == "__main__":
    unittest.main()
