from collections import Counter
import unittest

from select_ios_core_work import fixture_lane_seconds, route_consumers, trial_fixture_pool_route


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

    def test_trial_moves_one_ordinary_shard_and_preserves_order_and_inventory(self):
        rows = [{"shard": shard, "provider": "bitrise-A3", "pool_slot": 3, "expected_count": 2}
                for shard in ("ui-13", "ui-14", "ui-01", "ui-02")]
        seconds = dict.fromkeys((r["shard"] for r in rows), 500)
        moved = trial_fixture_pool_route(rows, seconds, {("A1", 0): 70, ("A1", 1): 60})
        expected = [*rows]
        expected[2] = {**rows[2], "provider": "bitrise-A1", "pool_slot": 1}
        self.assertEqual(moved, expected)

    def test_trial_keeps_baseline_when_only_equal_capacity_would_benefit(self):
        rows = [{"shard": "ui-02", "provider": "bitrise-A3", "pool_slot": 0}]
        self.assertEqual(trial_fixture_pool_route(rows, {"ui-02": 100},
                                                 {("A3", 0): 390, ("A1", 0): 300}), rows)

    def test_trial_is_inactive_without_fixtures_or_third_pool(self):
        rows = [{"shard": "ui-01"}]
        for enabled, fixtures in ((True, {}), (False, {("A1", 0): 40})):
            self.assertEqual(route_consumers(rows, [50], enabled, fixtures, trial=True),
                             route_consumers(rows, [50], enabled, fixtures))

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
