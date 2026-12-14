"""Create quiet synthetic stereo beat tracks for the muted engine probes."""
from pathlib import Path
import math
import struct
import sys
import wave

folder = Path(sys.argv[1])
for name, seconds, bpm in [('long', 200, 120), ('short', 12, 126), ('second', 190, 126)]:
    with wave.open(str(folder / (name + '.wav')), 'wb') as f:
        f.setparams((2, 2, 44100, 0, 'NONE', 'NONE'))
        pulse = b''.join(struct.pack('<h', int(400 * math.sin(i * .02) * math.exp(-i / 800))) * 2
                         for i in range(round(44100 * 60 / bpm)))
        f.writeframes(pulse * round(seconds * bpm / 60))
