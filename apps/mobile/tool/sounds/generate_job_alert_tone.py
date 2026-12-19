"""The job alert tone (ADR-0059): three short two-tone beeps, about two seconds.

    python apps/mobile/tool/sounds/generate_job_alert_tone.py [OUT.wav]

Writes apps/mobile/android/app/src/main/res/raw/job_alert.wav, or OUT.wav to preview a change.
The tone is original: synthesised here from two sine waves, with no sample or recording involved.
Standard library only, and deterministic, so running it again reproduces the committed file byte
for byte.

Each beep is 300 ms at 880 Hz rising to 300 ms at 1320 Hz, a fifth above: bright, and easy to pick
out over traffic on a phone speaker. Beeps sound at 0-600, 800-1400 and 1600-2200 ms, the same
windows as the vibration (`jobAlertVibrationMs` in lib/app/job_alerts.dart, `vibrate_timings` in
supabase/functions/_shared/notifications/fcm.ts). 16-bit mono PCM at 44.1 kHz, peaking at -3 dBFS,
with 10 ms fades so no beep starts or stops with a click.

Android fixes a channel's sound when the channel is first created. A new tone for phones that
already have `job_alerts` needs a new channel id as well as a new file.
"""

import math
import struct
import sys
import wave
from pathlib import Path

RATE = 44_100
PEAK_DBFS = -3.0
LOW_HZ, HIGH_HZ = 880.0, 1320.0
HALF_BEEP_S = 0.3
GAP_S = 0.2
BEEPS = 3
FADE_S = 0.010

OUT = Path(__file__).resolve().parents[2] / "android/app/src/main/res/raw/job_alert.wav"


def beep() -> list[float]:
    """One beep, low half then high half. The phase carries across the change of pitch, so the
    wave never jumps; only the start and the end are faded."""
    n_half = round(HALF_BEEP_S * RATE)
    n_fade = round(FADE_S * RATE)
    samples: list[float] = []
    phase = 0.0
    for hz in (LOW_HZ, HIGH_HZ):
        step = 2 * math.pi * hz / RATE
        for _ in range(n_half):
            samples.append(math.sin(phase))
            phase += step
    n = len(samples)
    for i in range(n_fade):
        gain = 0.5 - 0.5 * math.cos(math.pi * i / n_fade)  # raised cosine, 0 to 1
        samples[i] *= gain
        samples[n - 1 - i] *= gain
    return samples


def tone() -> list[float]:
    one = beep()
    gap = [0.0] * round(GAP_S * RATE)
    out: list[float] = []
    for i in range(BEEPS):
        if i:
            out.extend(gap)
        out.extend(one)
    return out


def write(path: Path) -> None:
    peak = 10 ** (PEAK_DBFS / 20) * 32767
    frames = b"".join(struct.pack("<h", round(s * peak)) for s in tone())
    path.parent.mkdir(parents=True, exist_ok=True)
    with wave.open(str(path), "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(RATE)
        w.writeframes(frames)


if __name__ == "__main__":
    target = Path(sys.argv[1]) if len(sys.argv) > 1 else OUT
    write(target)
    print(f"wrote {target}")
