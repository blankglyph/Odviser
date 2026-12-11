import io
import tempfile
import unittest
from pathlib import Path
from unittest.mock import Mock, patch

from graph import EDGE, WORD, compare_graph, verify_reverse
from stream import observe


class GraphTests(unittest.TestCase):
    def test_generation_end_arrives_after_length_sample(self):
        content = b'execution {}\nfinished {"ok":true}\n'
        class Growing(io.BytesIO):
            appended = False
            def seek(self, offset, whence=0):
                pos = super().seek(offset,whence)
                if whence==2 and not self.appended:
                    self.appended=True
                    self.write(b"generation-end\n")
                return pos
        path=Mock()
        path.parent=Path.cwd()
        path.open.return_value=Growing(content)
        proc=Mock()
        proc.poll.return_value=None
        with patch("stream.sample",return_value=(0,1,1)), patch("stream.memory",return_value=(1,10**10)):
            end,lo,hi,meta,peak=observe(proc,path,0,True,5)
        self.assertEqual(hi,len(content))
        self.assertEqual(end,len(content)+len(b"generation-end\n"))

    def test_reverse_multiplicity_and_metadata(self):
        with tempfile.TemporaryDirectory() as d:
            root = Path(d)
            a = (1,2,3,4,1,5)
            b = (2,1,-3,4,1,5)
            def write(rows):
                (root/"bound.graph").write_bytes(WORD.pack(9)+b"".join(EDGE.pack(*x) for x in
                    [a,a,(0,)*6,*rows,(0,1,0,0,0,0)])+b"graph-end")
            write([b,b])
            verify_reverse(root,chunk=1)
            self.assertGreater(compare_graph(root,root,"same"),0)
            for rows in ([b],[b,b,b],[b,(2,1,3,4,1,5)],[b,(2,1,-3,4,1,6)]):
                write(rows)
                with self.assertRaisesRegex(ValueError,"unpaired"):
                    compare_graph(root,root,"identically wrong")
            write([b,b])
            p = root/"bound.graph"
            p.write_bytes(p.read_bytes()[:-1])
            with self.assertRaisesRegex(ValueError,"truncated"):
                compare_graph(root,root,"truncated")


if __name__ == "__main__":
    unittest.main()
