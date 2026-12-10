import json
from pathlib import Path
import tempfile
import unittest

from worker_scaling import summarize


class Scaling(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)

    def sample(self, width, readers, seconds, limited=False, binary="exe"):
        path = self.root / str(width)
        header = dict(workers=width, repeats=1, hardware={}, flags=[], binaries={"engine": binary})
        engine = dict.fromkeys("files declarations allocations groups outcomes owners releases resets warnings".split(), 1)
        engine.update(limits={"overview": limited}, storage={"order_workers": readers},
                      complete_ns=seconds*10**9, retained_rss_bytes=2**20)
        row = dict(engine=engine, status="ok", cache="cold", mode="engine", dataset={},
                   peak_bytes=2**21, cache_bytes=123, cpu_ns=10**9)
        path.write_text(json.dumps(header)+"\n"+json.dumps(row))
        return path

    def test_actual_width_and_requested_efficiency(self):
        result = summarize([self.sample(1, 1, 10), self.sample(8, 4, 5)])
        wider = result["scaling"][1]
        self.assertEqual(wider["readers"]["order_workers"], [4])
        self.assertEqual(wider["efficiency"], 0.25)
        self.assertEqual(wider["peak_mib"], 2)

    def test_rejects_mixed_or_incomplete_controls(self):
        control = self.sample(1, 1, 10)
        with self.assertRaises(ValueError):
            summarize([control, self.sample(4, 4, 6, limited=True)])
        with self.assertRaises(ValueError):
            summarize([control, self.sample(4, 4, 6, binary="other")])
        with self.assertRaises(ValueError):
            summarize([control, self.sample(2, 3, 6)])
        with self.assertRaises(ValueError):
            summarize([self.sample(2, 2, 6)])
