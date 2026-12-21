import tempfile
import unittest
import wave
from pathlib import Path
from unittest.mock import patch

from scribe_daemon.recorder import DesktopRecorder


class RecordingTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.rec = DesktopRecorder(Path(tmp.name))
        self.rec._recording = True
        self.rec._wav_path = Path(tmp.name) / 'sample.wav'

    def test_empty_capture_does_not_claim_success(self):
        with self.assertRaisesRegex(RuntimeError, 'No audio captured'):
            self.rec.stop()
        self.assertFalse(self.rec._wav_path.exists())
        self.assertFalse(self.rec.status()['recording'])

    @patch('scribe_daemon.recorder.transcribe_elevenlabs_diarize', return_value=None)
    def test_audio_without_transcript(self, transcribe):
        pcm = bytearray(b'\x10\x00' * 16000)
        self.rec._buffers = [pcm]
        self.assertTrue(self.rec.start()['recording'])
        _, path, _, segments = self.rec.stop()
        self.assertIsNone(segments)
        with wave.open(str(path)) as audio:
            self.assertEqual(audio.readframes(16000), pcm)
