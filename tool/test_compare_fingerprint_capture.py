"""核对 HTTP/2 独立请求和同档在途请求的优先级证据。"""
import copy
import unittest

from compare_fingerprint_capture import fetch_priority_matches


class FetchPriorityTest(unittest.TestCase):
    def setUp(self):
        self.sampled = {'dependency': {'dependency_id': 9, 'weight': 219, 'is_exclusive': True}}
        self.root = self.priority(0)
        self.last = self.priority(5)
        self.parallel = {
            'requests': [{'connection_id': 8} for _ in range(4)],
            'streams': [dict(self.priority(parent), stream_id=stream)
                        for stream, parent in [(1, 0), (3, 1), (5, 3), (7, 5)]],
        }

    def priority(self, parent):
        return {'dependency': dict(self.sampled['dependency'], dependency_id=parent)}

    def test_single_request_reanchors_to_root(self):
        self.assertTrue(fetch_priority_matches(self.sampled, self.root))
        self.assertFalse(fetch_priority_matches(self.sampled, self.sampled))
        self.assertFalse(fetch_priority_matches(self.sampled, self.last))

    def test_parallel_requires_exact_inflight_chain_and_last_snapshot(self):
        self.assertTrue(fetch_priority_matches(self.sampled, self.last, self.parallel))
        self.assertFalse(fetch_priority_matches(self.sampled, self.root, self.parallel))
        for change in ({'dependency_id': 0}, {'dependency_id': 1}, {'weight': 42},
                       {'dependency_id': 9}, {'is_exclusive': False}):
            with self.subTest(change=change):
                group = copy.deepcopy(self.parallel)
                group['streams'][2]['dependency'].update(change)
                self.assertFalse(fetch_priority_matches(self.sampled, self.last, group))

    def test_incomplete_or_mixed_evidence_is_rejected(self):
        for change in (lambda g: g.clear(),
                       lambda g: g['requests'][0].update(connection_id=1),
                       lambda g: g['streams'].pop(),
                       lambda g: g['streams'][1].pop('dependency'),
                       lambda g: g['streams'][1].update(stream_id=1),
                       lambda g: g['streams'][-1].update(stream_id=8)):
            group = copy.deepcopy(self.parallel)
            change(group)
            self.assertFalse(fetch_priority_matches(self.sampled, self.last, group))

    def test_nonexclusive_and_absent_priority_do_not_form_a_chain(self):
        for priority in ({'dependency': None},
                         {'dependency': dict(self.root['dependency'], is_exclusive=False)}):
            group = copy.deepcopy(self.parallel)
            for stream in group['streams']:
                stream.update(priority)
            self.assertTrue(fetch_priority_matches(priority, priority, group))
            group['streams'][1].update(self.priority(1))
            self.assertFalse(fetch_priority_matches(priority, priority, group))


if __name__ == '__main__':
    unittest.main()
