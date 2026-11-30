"""pgTAP 75 runs the vectors in contracts/v1/fixtures/meet/contact_filter_cases.json, copied into the
test by meet_filter_vectors.py. These tests fail when the copy has drifted from the fixture, and
pin the encoder that keeps the copy ASCII and exact.

    python -m unittest discover -s supabase/tools -p 'test_*.py'
"""

import json
import unittest
from pathlib import Path

import meet_filter_vectors as m

ROOT = Path(__file__).resolve().parents[2]


class InStep(unittest.TestCase):
    def test_pgtap_75_carries_every_vector_in_the_fixture(self):
        data = json.loads((ROOT / m.FIXTURE).read_text(encoding="utf-8"))
        test_sql = (ROOT / m.TEST_FILE).read_text(encoding="utf-8")
        self.assertEqual(
            m.current_block(test_sql), m.generate(data),
            "pgTAP 75 is out of step: run python supabase/tools/meet_filter_vectors.py --write")

    def test_the_check_mode_agrees(self):
        self.assertEqual(m.main([str(ROOT)]), 0)

    def test_every_vector_and_step_is_in_the_block(self):
        data = json.loads((ROOT / m.FIXTURE).read_text(encoding="utf-8"))
        block = m.generate(data)
        for case in data["cases"]:
            self.assertIn(m.sql_text(case["id"]), block)
        steps = sum(len(s["steps"]) for s in data["sequences"])
        self.assertEqual(block.count("\n  ('seq-"), steps)


class Encoder(unittest.TestCase):
    def test_plain_text_is_a_plain_literal(self):
        self.assertEqual(m.sql_text("I'm 25"), "'I''m 25'")
        self.assertEqual(m.sql_text(None), "NULL")

    def test_anything_else_is_an_ascii_unicode_escape(self):
        # A zero-width joiner, a backslash, a quote, the naira sign and a tag character.
        literal = m.sql_text("0803\u200D1\\2'3\u20A6\U000e0041")
        self.assertTrue(literal.isascii())
        self.assertEqual(literal, "U&'0803\\200D1\\\\2''3\\20A6\\+0E0041'")

    def test_the_whole_generated_block_is_ascii(self):
        data = json.loads((ROOT / m.FIXTURE).read_text(encoding="utf-8"))
        self.assertTrue(m.generate(data).isascii())


if __name__ == "__main__":
    unittest.main()
