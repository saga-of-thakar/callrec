"""The parts of transcribe.py that need no model. Needs ffmpeg."""
import os, subprocess, sys, tempfile, unittest
from pathlib import Path
sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "scripts"))
import transcribe as t


class T(unittest.TestCase):
    def test_loops_on_silence_are_collapsed(self):
        self.assertEqual(t.collapse_repeats("Thik hai. Thik hai. Thik hai. Thik hai."), "Thik hai.")
        self.assertEqual(t.collapse_repeats("haan haan, chalo"), "haan haan, chalo")   # twice is normal speech

    def test_own_terms_change_whole_words_only(self):
        with tempfile.NamedTemporaryFile("w", suffix=".txt") as f:
            f.write("# names\nsap = SAP\npo's = POs\n"); f.flush()
            terms = t.load_terms(Path(f.name))
        self.assertEqual(t.fix_terms("Sap mein po's, disappear nahi", terms), "SAP mein POs, disappear nahi")
        self.assertEqual(t.load_terms(Path("/no/such")), [])

    def test_cuts_fall_in_pauses_and_pieces_fit_the_model(self):
        with tempfile.TemporaryDirectory() as d:
            f = os.path.join(d, "a.wav")   # 60 s: 9 s of tone, 1 s of silence, again and again
            subprocess.run(["ffmpeg", "-nostdin", "-v", "error", "-f", "lavfi", "-i",
                            "sine=d=60,volume='if(lt(mod(t,10),9),1,0)':eval=frame", f], check=True)
            cuts, hard = t.cut_points(f, 60.0)
        self.assertEqual(hard, 0)
        self.assertTrue(all(b - a <= t.MAX_PIECE for a, b in zip(cuts, cuts[1:])))
        self.assertTrue(all(9 <= c % 10 <= 10 for c in cuts[1:-1]), cuts)


if __name__ == "__main__":
    unittest.main()
