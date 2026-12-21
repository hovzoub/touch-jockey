# The audio genre model for tj-genres.sh. essentia-tensorflow has wheels for x86-64 Linux only,
# so on Apple silicon this runs under Docker's emulation (about 2–8 s a track).
FROM --platform=linux/amd64 python:3.10-slim
RUN pip install --no-cache-dir essentia-tensorflow
WORKDIR /work
