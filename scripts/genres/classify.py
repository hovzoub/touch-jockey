"""Guesses music styles from audio with Essentia's Discogs-EffNet model (400 Discogs styles).

Runs inside the tj-essentia container (see Dockerfile), started by tj-genres.sh. Reads one
"<container path>\t<library path>" line per track on stdin and writes one line per track on
stdout: "TJ\t" + JSON {"path", "styles": [[label, score], …top 5], "seconds"} or {"path", "error"}.
Other output (Essentia's own logging) doesn't start with "TJ\t".
"""
import json
import sys
import time

import essentia
import numpy as np
from essentia.standard import MonoLoader, TensorflowPredict2D, TensorflowPredictEffnetDiscogs

essentia.log.infoActive = False
essentia.log.warningActive = False

M = "/models/"
labels = json.load(open(M + "genre_discogs400-discogs-effnet-1.json"))["classes"]
embed = TensorflowPredictEffnetDiscogs(graphFilename=M + "discogs-effnet-bs64-1.pb", output="PartitionedCall:1")
head = TensorflowPredict2D(graphFilename=M + "genre_discogs400-discogs-effnet-1.pb",
                           input="serving_default_model_Placeholder", output="PartitionedCall:0")


def emit(obj):
    sys.stdout.write("TJ\t" + json.dumps(obj) + "\n")
    sys.stdout.flush()


for line in sys.stdin:
    line = line.rstrip("\n")
    if not line:
        continue
    inside, path = line.split("\t", 1)
    start = time.time()
    try:
        audio = MonoLoader(filename=inside, sampleRate=16000, resampleQuality=4)()
        scores = head(embed(audio)).mean(axis=0)
        top = np.argsort(scores)[::-1][:5]
        emit({"path": path, "styles": [[labels[i], round(float(scores[i]), 4)] for i in top],
              "seconds": round(time.time() - start, 1)})
    except Exception as e:  # an unreadable file: report it and go on
        emit({"path": path, "error": str(e)[:200]})
