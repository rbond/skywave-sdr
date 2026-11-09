"""Convert 8 MS/s signed 16-bit interleaved IQ to an ATSC 1.0 transport stream."""

import argparse
import json
import os
import time
from pathlib import Path

import numpy as np
from gnuradio import blocks, dtv, gr

SAMPLE_RATE = 8_000_000


def measure_signal(path):
    bins = 65_536
    raw = np.fromfile(path, dtype="<i2", count=bins * 2 * 16)
    if len(raw) < bins * 2:
        return None
    raw = raw[:len(raw) // (bins * 2) * bins * 2].reshape(-1, bins, 2)
    samples = raw[:, :, 0] + 1j * raw[:, :, 1]
    power = np.mean(abs(np.fft.fftshift(np.fft.fft(samples * np.hanning(bins), axis=1), axes=1)) ** 2, axis=0)
    frequencies = np.fft.fftshift(np.fft.fftfreq(bins, 1 / SAMPLE_RATE))
    pilot_distance = abs(frequencies - (-3_000_000 + 309_440))
    pilot = np.max(power[pilot_distance <= 14_000])
    around_pilot = np.mean(power[(pilot_distance >= 18_000) & (pilot_distance <= 80_000)])
    channel = np.mean(power[(abs(frequencies) <= 2_400_000) & (abs(frequencies) >= 150_000)])
    lower_edge = np.mean(power[(frequencies >= -3_600_000) & (frequencies <= -3_200_000)])
    upper_edge = np.mean(power[(frequencies >= 3_200_000) & (frequencies <= 3_600_000)])
    floor = np.finfo(float).tiny
    return {
        "pilotDB": float(10 * np.log10(max(pilot, floor) / max(around_pilot, floor))),
        "contrastDB": float(10 * np.log10(max(channel, floor) / max(min(lower_edge, upper_edge), floor))),
    }


def packet_error_percent(path):
    packets = errors = 0
    with open(path, "rb") as transport:
        while data := transport.read(188 * 4096):
            size = len(data) // 188
            headers = np.frombuffer(data[:size * 188], dtype=np.uint8).reshape(-1, 188)
            errors += np.count_nonzero((headers[:, 0] != 0x47) | ((headers[:, 1] & 0x80) != 0))
            packets += size
    return float(100 * errors / packets) if packets else None


class TransportMonitor(gr.sync_block):
    def __init__(self, status):
        packet = (np.uint8, 188)
        super().__init__("Transport health", [packet], [packet])
        self.status = status
        self.packets = self.errors = 0
        self.updated = time.monotonic()

    def work(self, inputs, outputs):
        packets = inputs[0]
        outputs[0][:len(packets)] = packets
        self.packets += len(packets)
        self.errors += np.count_nonzero((packets[:, 0] != 0x47) | ((packets[:, 1] & 0x80) != 0))
        now = time.monotonic()
        if now - self.updated >= 1:
            report = self.status.with_suffix(".tmp")
            report.write_text(json.dumps({"packetErrorPercent": float(100 * self.errors / self.packets)}))
            report.replace(self.status)
            self.packets = self.errors = 0
            self.updated = now
        return len(packets)


def live(status):
    # Reserve the original stdout for transport packets and send GNU Radio diagnostics to stderr.
    transport_fd = os.dup(1)
    os.dup2(2, 1)
    radio = gr.top_block("Skywave live ATSC 1.0")
    source = blocks.file_descriptor_source(gr.sizeof_short, 0)
    samples = blocks.interleaved_short_to_complex()
    decoder = dtv.atsc_rx(SAMPLE_RATE, 1.2)
    monitor = TransportMonitor(status)
    radio.connect(source, samples, decoder, blocks.stream_to_vector(gr.sizeof_char, 188), monitor,
                  blocks.vector_to_stream(gr.sizeof_char, 188), blocks.file_descriptor_sink(gr.sizeof_char, transport_fd))
    radio.start()
    status.with_suffix(".ready").touch()
    radio.wait()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("iq", nargs="?")
    parser.add_argument("transport", nargs="?")
    parser.add_argument("--signal")
    parser.add_argument("--live", type=Path, metavar="STATUS_FILE")
    args = parser.parse_args()
    if args.live:
        live(args.live)
        return
    if not args.iq or not args.transport:
        parser.error("specify IQ and transport files, or use --live")

    radio = gr.top_block("Skywave ATSC 1.0")
    source = blocks.file_source(gr.sizeof_short, args.iq)
    complex_samples = blocks.interleaved_short_to_complex()
    decoder = dtv.atsc_rx(SAMPLE_RATE, 1.2)
    sink = blocks.file_sink(gr.sizeof_char, args.transport)
    radio.connect(source, complex_samples, decoder, sink)
    radio.run()
    sink.close()

    if args.signal:
        signal = measure_signal(args.iq)
        if signal:
            signal["packetErrorPercent"] = packet_error_percent(args.transport)
        with open(args.signal, "w", encoding="utf-8") as output:
            json.dump(signal, output)


if __name__ == "__main__":
    main()
