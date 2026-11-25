#!/usr/bin/env python3
"""Check signed decoders with saved samples and a finite, receiver-free ATSC graph.

Usage: check_macos_decoders.py APP EDITION LOG_DIRECTORY WSJTX_SAMPLE_DIRECTORY
"""
import argparse
import json
import os
from pathlib import Path
import re
import shutil
import subprocess


ATSC_CHECK = '''import runpy, pathlib, sys
from gnuradio import gr, blocks, dtv
import numpy as np
m=runpy.run_path(sys.argv[1])
monitor=m['TransportMonitor'](pathlib.Path(sys.argv[2]))
top=gr.top_block('Signed offline ATSC check')
source=blocks.vector_source_c([0j]*65536,False)
decoder=dtv.atsc_rx(8000000,1.2)
sink=blocks.null_sink(gr.sizeof_char)
top.connect(source,decoder,sink)
top.run()
callbacks=gr.top_block('Signed Python callback check')
packets=([0x47]+[0]*187)*128
source=blocks.vector_source_b(packets,False)
sink=blocks.vector_sink_b()
callbacks.connect(source,blocks.stream_to_vector(1,188),monitor,blocks.vector_to_stream(1,188),sink)
callbacks.run()
if len(sink.data()) != len(packets):
    raise RuntimeError('Python monitor failed to process every synthetic packet')
print('PASS: NumPy, GNU Radio Python subclass and finite synthetic ATSC graph under Hardened Runtime')
'''


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path)
    parser.add_argument("edition", choices=["with-ATSC", "without-ATSC"])
    parser.add_argument("logs", type=Path)
    parser.add_argument("samples", type=Path)
    args = parser.parse_args()
    app, logs, samples = args.app.resolve(), args.logs.resolve(), args.samples.resolve()
    logs.mkdir(parents=True, exist_ok=True)
    env = {key: value for key, value in os.environ.items() if not key.startswith("DYLD_")}
    env.update(PATH="/usr/bin:/bin", OMP_NUM_THREADS="2", PYTHONDONTWRITEBYTECODE="1")

    def run(command, name, cwd=None):
        result = subprocess.run([str(arg) for arg in command], cwd=cwd, env=env,
                                text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=120)
        (logs / (name + ".log")).write_text(result.stdout)
        if result.returncode:
            raise RuntimeError(f"{name} failed ({result.returncode}): {result.stdout[-1800:]}")
        return result.stdout

    tools = app / "Contents/Resources/DecoderTools"
    jt9 = tools / "wsjt-x/jt9-arm64/bin/jt9"
    wsprd = tools / "wsjt-x/wsprd-arm64/wsprd"
    counts = {}
    for mode, period, filename, marker in [("FT8", "15.0", "210703_133430.wav", "~"),
                                           ("FT4", "7.5", "000000_000002.wav", "+")]:
        folder = logs / mode
        folder.mkdir(exist_ok=True)
        shutil.copy2(samples / mode / filename, folder / filename)
        output = run([jt9, "--" + mode.lower(), "-p", period, "-c", "b", "-x", "b",
                      "-L", "100", "-H", "3200", "-a", folder, "-t", folder, filename], mode, folder)
        pattern = r"^\s*\d{4,6}\s+-?\d+\s+[-.\d]+\s+\d+\s+" + re.escape(marker)
        counts[mode] = sum(bool(re.match(pattern, line)) for line in output.splitlines())
        if "<DecodeFinished>" not in output or counts[mode] < 10:
            raise RuntimeError(f"{mode} sample failed: {counts[mode]} messages")

    folder = logs / "WSPR"
    folder.mkdir(exist_ok=True)
    filename = "150426_0918.wav"
    shutil.copy2(samples / "WSPR" / filename, folder / filename)
    for name in ["ALL_WSPR.TXT", "ALL_WSPR.TXT.old"]:
        (folder / name).unlink(missing_ok=True)
    run([wsprd, "-a", folder, "-f", "14.095600", "-w", folder / filename], "WSPR", folder)
    counts["WSPR"] = len((folder / "ALL_WSPR.TXT").read_text().splitlines())
    if counts["WSPR"] < 9:
        raise RuntimeError(f"WSPR sample failed: {counts['WSPR']} spots")

    if args.edition == "with-ATSC":
        run([tools / "broadcast-tv/runtime/bin/python", "-I", "-B", "-c", ATSC_CHECK,
             app / "Contents/Resources/ATSCDecode.py", logs / "synthetic-status"], "ATSC-offline")
    (logs / "results.json").write_text(json.dumps(counts, indent=2) + "\n")
    print(f"PASS {args.edition}: offline signed decoder samples {counts}", flush=True)


if __name__ == "__main__":
    main()
