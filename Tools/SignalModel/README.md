# Skywave waterfall model v1

The Mac app uses a fixed Core ML classifier to compare broad modulation families in saved observations. Create ML runs only in this developer tool. No captures, download, GPU, receiver or external Python environment are required.

## Reproduce

From the repository root on a Mac with full Xcode installed, run `zsh Tools/SignalModel/train.sh`. The default output is `.build/signal-model/`. An explicit output directory is also accepted. Keep the generated `SkywaveModulation.mlmodel` and `SkywaveModulationReport.json` together. Xcode compiles the copies in `SkywaveSDR/` into the Mac target. Model training can vary across toolchains.

Check the actual compiled resources by running the following with your Mac app path.

```sh
zsh Tools/SignalModel/train.sh --check .build/Hunt-Mac/Build/Products/Debug/SkywaveSDR.app
```

This recreates the synthetic input sets and runs the bundled model on both test sets. It checks the raw prediction counts and normalized example images against the bundled report. It does not fit another model. Change the version and reserve fresh seed partitions when changing the training distribution, features or acceptance policy.

## Method

- Generate complex baseband snapshots at channelized sample rates. Vary spectral tilt, modulation depth, deviation, keying speed, fading, drift, sub-bin frequency offset, gain, nearby emitters and noise. Use a Hann window and FFT, display pooling for coarse FM and a crop based on measured energy. These are simulations. The generator cannot reproduce every channel, antenna, interfering signal or receiver.
- Apply the same 32 × 32 preparation as the Mac. Features include simultaneous sideband energy, occupancy in Hz, symmetry, persistence, motion and changes over time. The model uses only the normalized pixels and the physical scale of the crop. No absolute frequency, service, labels from the library, setup identifiers or schedule data enter the feature vector.
- Fit a boosted tree classifier on 1,200 examples each of AM, NFM, WFM, SSB, resolvable two-tone FSK, Carrier and Other. Other includes noise, spurs, hopping and swept tones, and random keyed symbols. The generator uses deterministic seed partitions, with training in 5 and final tests in 8 and 9. Exclude exact normalized duplicates across partitions. Partitions 1–4 and 6–7 were set aside for development.
- Use the first held-out example per class for the on-device demonstration. Test counts include these examples. Each test has 1,200 target signals and 200 negative controls. The second test changes the harmonic envelope, signal levels, fading, drift and interference. Both tests share simulator assumptions.
- Return Unknown for Other, scores below 0.75, leads below 0.55 over the second class, and bins outside 100–8,000 Hz. Above 1,000 Hz per stored column only WFM can be reported. These cutoffs are conservative heuristics. Scores are uncalibrated on real signals.

| Synthetic test | Correct targets | Wrong targets | Unknown targets | Controls rejected |
| --- | ---: | ---: | ---: | ---: |
| Held out | 1,046 | 15 | 139 | 197 / 200 |
| Changed conditions | 963 | 42 | 195 | 193 / 200 |

Unknown counts against target detection. It is the desired outcome for controls. AM with weak sidebands is frequently confused with a steady carrier. USB and LSB share one class. The model does not decode messages, recognize stations, classify individual protocols or use the optional fine spectrum, audio or raw I/Q files.

## Receiver validation

Use observations from a separate session. Label only known signals before viewing model predictions. Model check compares only export-eligible confirmations in the selected scope with recognized family labels. This keeps repeat groups, conflicts and rejected labels out of the score. Unreviewed previews may include repeat observations. A small or single-family session does not establish general accuracy. For future training with real data, reserve independent receiver sessions and avoid the same frequencies and repeated transmissions crossing splits.
