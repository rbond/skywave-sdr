# Skywave waterfall models

The Mac app ships with a fixed Core ML classifier for broad modulation families. This developer tool reproduces the bundled v1.0 model using synthetic data. The Mac can also use Create ML to train a separate v1.1-local candidate from synthetic data and confirmed captures. Both paths use the same Swift generator, feature extraction, tree parameters and evaluation rules.

## Reproduce the bundled model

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

Label only known signals before viewing model predictions. Model check compares only export-eligible confirmations in the selected scope with recognized family labels. This keeps repeat groups, conflicts and rejected labels out of the score. Unreviewed previews may include repeat observations.

## Train and compare on the Mac

**Train & compare** creates a separate candidate from the original 8,400 synthetic training examples plus eligible, confirmed local observations. It excludes captures outside the supported resolution for their family. The training library and its labels stay on the Mac. The developer tool does not read the training library.

With confirmations from at least two reception nights, Skywave reserves the most recent night across receivers for testing. With only one night, all eligible captures go into training and only the synthetic tests are available. Exact duplicate images cannot appear across training and evaluation. Both models classify the same reserved examples and both synthetic sets from the table above.

Compare correct, wrong and Unknown counts together. Look for higher errors on other families and more accepted controls. A small test, a single family, or repeated observations of one transmitter across nights provide limited evidence. Gather new independent nights before treating a gain as reproducible. The local model and comparison are saved together. Training does not replace the bundled classifier.

## Readiness and controls

Readiness counts unique, supported confirmations across all sessions before the whole-night split. The 100-per-family goal affects the dashboard only. A confirmed noise or interference sample maps to the internal Other class. A rejection, Unknown or the free-text label Other never supplies a control. For an explicitly confirmed low-contrast control, the normalizer uses a 4 dB floor to avoid magnifying small fluctuations. Flat and clipped inputs remain excluded. Controls are reported separately as rejections or false identifications.

Training history compares local candidates only for matching benchmarks. A real test set is identified by the reserved morning, labels and a digest of the actual test inputs. Legacy reports can still be viewed. Synthetic comparisons use the fixed versioned partitions and require identical bundled results. Avoid tuning repeatedly against a single night and evaluating on that same night.
