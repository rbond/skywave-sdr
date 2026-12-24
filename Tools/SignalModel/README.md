# Skywave waterfall models

The Mac app ships with a fixed Core ML waterfall classifier. This developer tool reproduces the bundled v2.0 model using synthetic RF. The Mac can also use Create ML to train a separate v2.1-local candidate from synthetic data and confirmed captures. Both paths use the same Swift generator, feature extraction, tree parameters and evaluation rules.

## Reproduce the bundled model

From the repository root on a Mac with full Xcode installed, run `zsh Tools/SignalModel/train.sh`. The default output is `.build/signal-model/`. An explicit output directory is also accepted. Copy the generated `SkywaveModulation.mlmodel`, `SkywaveModulationReport.json` and `ClassifierExamples.json` together into `SkywaveSDR/` before building the Mac target. The tool replays the 51 original AM-depth inputs in the checked-in Help fixture to record new demonstration scores. Those demonstration pixels never enter training. Model training can vary across toolchains.

Check the actual compiled resources by running the following with your Mac app path.

```sh
zsh Tools/SignalModel/train.sh --check .build/Hunt-Mac/Build/Products/Debug/SkywaveSDR.app
```

This recreates the synthetic input sets and runs the bundled model on both test sets. It checks the raw prediction counts and normalized example images against the bundled report. It does not fit another model. Change the version and reserve fresh seed partitions when changing the training distribution, features or acceptance policy.

## Method

- Generate complex baseband snapshots at channelized sample rates. Vary spectral tilt, modulation depth, deviation, keying speed, fading, drift, sub-bin frequency offset, gain, nearby emitters and noise. Use a Hann window and FFT, display pooling for coarse FM and an energy-based crop for ordinary waterfalls.
- For the narrow examples, sample 64 short windows across a sequence of symbols. Simulate four-tone FT4, eight-tone FT8 and four-tone WSPR with their respective symbol lengths, counts and spacings. Use continuous phase and approximate the smooth transitions of FT4 and FT8. Include JT9-like signals in MFSK, RTTY-like shifts in FSK, and carriers and controls at matching scales. Vary the FFT grid, with a crop typically 48 columns wide. These simulations approximate signal shapes. They do not transmit, encode or decode messages.
- Apply the same 32 × 32 preparation as the Mac. Features include simultaneous sideband energy, occupancy in Hz, symmetry, persistence, motion and changes over time. The model uses only the normalized pixels and the physical scale of the crop. No absolute frequency, service, labels from the library, setup identifiers or schedule data enter the feature vector.
- Fit a boosted tree classifier on 1,200 examples each of AM, NFM, WFM, SSB, resolvable two-tone FSK, Carrier, FT4, FT8, WSPR, MFSK and Other. Other includes noise, spurs, hopping and swept tones, and random keyed symbols. Seed partitions 1–9 belong to v1. The generator reserves 10–12 for development and uses 13 for training and 14 and 15 for the final tests. Exclude exact normalized duplicates across partitions.
- Use the first held-out example per class for the on-device demonstration. Test counts include these examples. Each test has 2,000 target signals and 200 negative controls. The second test changes the harmonic envelope, signal levels, fading, drift, frequency sampling and interference. Both tests share simulator assumptions.
- Return Unknown for Other, scores below 0.75, leads below 0.55 over the second class and unsupported resolution. The same per-family scale limits apply when qualifying confirmations, fitting a local model and deciding predictions. Scores are uncalibrated on real signals.

| Family | Original Hz per stored column |
| --- | ---: |
| WSPR | 0.25 to 12,000 / 8,192 (about 1.46) |
| FT8 | 0.25 to 6.25 |
| FT4 | 0.25 to 12,000 / 576 (about 20.83) |
| MFSK | 0.25 to 100 |
| FSK, Carrier | 0.25 to 1,000 |
| AM, NFM, SSB | 100 to 1,000 |
| WFM | 100 to 8,000 |
| Other | 0.25 to 8,000 |

The bin spacing check is necessary but cannot establish a protocol. A 250 Hz monitoring waterfall cannot resolve FT4, FT8, WSPR or narrow MFSK. A separate fine spectrum does not change that waterfall. Decoder-confirmed samples use a new high-resolution crop from the same received window as the decode. A mode-specific crop can itself influence physical width and shape, so the model score is not independent confirmation of a decoder label.

| Synthetic test | Correct targets | Wrong targets | Unknown targets | Controls rejected |
| --- | ---: | ---: | ---: | ---: |
| Held out | 1,831 | 33 | 136 | 198 / 200 |
| Changed conditions | 1,695 | 48 | 257 | 194 / 200 |

Unknown counts against target detection. It is the desired outcome for controls. AM with weak sidebands is frequently confused with a steady carrier. Other multitone signals can resemble specific digital modes. USB and LSB share one class. The model does not decode messages, recognize stations or use the optional fine spectrum, audio or raw I/Q files as features. The class mix and test inputs changed in v2.0, so higher aggregate scores cannot establish improvement over v1.0.

## Receiver validation

Label only known signals before viewing model predictions. Model check compares only export-eligible confirmations in the selected scope with recognized family labels at a supported resolution. This keeps repeat groups, conflicts, coarse digital labels and rejected labels out of the score. Unreviewed previews may include repeat observations. A receiver test on decoder-confirmed crops measures agreement on selected, successfully decoded signals. It cannot measure missed decodes or identify a transmitter.

## Train and compare on the Mac

**Train & compare** creates a separate candidate from the original 13,200 synthetic training examples plus eligible, confirmed local observations. It excludes captures outside the supported resolution for their family. The training library and its labels stay on the Mac. The developer tool does not read the training library.

With confirmations from at least two reception nights, Skywave reserves the most recent night across receivers for testing. With only one night, all eligible captures go into training and only the synthetic tests are available. Exact duplicate images cannot appear across training and evaluation. Both models classify the same reserved examples and both synthetic sets from the table above.

Compare correct, wrong and Unknown counts together. Look for higher errors on other families and more accepted controls. A small test, a single family, or repeated observations of one transmitter across nights provide limited evidence. Gather new independent nights before treating a gain as reproducible. The local model and comparison are saved together. Training does not replace the bundled classifier.

## Readiness and controls

Readiness counts unique, supported confirmations across all sessions before the whole-night split. The 100-per-family goal affects the dashboard only. A confirmed noise or interference sample maps to the internal Other class. A rejection, Unknown or the free-text label Other never supplies a control. For an explicitly confirmed low-contrast control, the normalizer uses a 4 dB floor to avoid magnifying small fluctuations. Flat and clipped inputs remain excluded. Controls are reported separately as rejections or false identifications.

Training history compares local candidates only for matching benchmarks. A real test set is identified by the reserved morning, labels and a digest of the actual test inputs. Legacy reports can still be viewed. Synthetic comparisons use the fixed versioned partitions and require identical bundled results. Avoid tuning repeatedly against a single night and evaluating on that same night.
