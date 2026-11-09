# Project-local HD Radio dependencies

No system packages were installed for HD support. Downloaded sources, tools and outputs stay inside Skywave SDR. Existing Homebrew librtlsdr/libusb from the earlier receiver setup are inputs for staging the local development bundle.

Pinned source versions:

- nrsc5: https://github.com/theori-io/nrsc5 commit 631abc16f0c09537c3acedba65dd18a7d0c15866. License: GPL-3.0-or-later; full terms in nrsc5/LICENSE. The sample recording in nrsc5/support/sample.xz is used only for regression testing.
- FAAD2: https://github.com/knik0/faad2 tag 2.11.2, commit 673a22a3c7c33e96e2ff7aae7c4d2bc190dfbf92. Apply nrsc5/support/faad2-hdc-support.patch; upstream license notices are retained in faad2/COPYING and its source files.
- FFTW: https://www.fftw.org/fftw-3.3.10.tar.gz. SHA-256: 56c932549852cddcfafdab3820b0200c7742675be92179e59e6215b340e26467. License: GPL-2.0-or-later; see fftw-3.3.10/COPYING.
- Build tool: CMake 4.4.4 from the public PyPI cmake wheel, installed with pip --target .build/tools --no-cache-dir. Executable: .build/tools/cmake/data/bin/cmake.

The application dynamically loads libskywavehd.dylib through HDBridge.c. The library contains statically linked patched FAAD2 and single-precision FFTW. The custom CMake build uses nrsc5’s published source list and its ARM NEON implementation.

Run `sh Tools/prepare_receiver_runtime.sh` after rebuilding the decoder or changing the USB library inputs. It stages rtl-sdr, libusb, and the HD decoder in `Vendor/receiver-runtime` with relocatable dependency paths. Xcode copies and signs these libraries in the app’s Frameworks folder. The running app loads them from its own bundle.

The staged USB libraries came from the current Apple silicon Mac and target macOS 27.0. The Xcode app’s nominal deployment setting does not establish older macOS support. A release needs reproducible builds from corresponding source at the intended deployment target and a distribution review for all dependencies, including rtl-sdr, libusb, and the HD stack. An optional local sandbox build uses `SkywaveSDR-SandboxTest.entitlements`.

## Rebuild with existing downloaded sources

FAAD2 has already been patched. FFTW has already been extracted and configured in .build/fftw. To rebuild its local static library:

```
cd .build/fftw
make -j4
make install
```

Then, from the project root:

```
sh Vendor/hd-build/build.sh
sh Tools/prepare_receiver_runtime.sh
```

All install destinations above are Vendor/hd-install inside the project. The signed library output is Vendor/hd-runtime/libskywavehd.dylib.

## Decoder regression

The XZ sample is expanded to .build/hd-sample.cu8 using Python's lzma module. Compile and run the Swift/C integration test:

```
clang -O2 -c SkywaveSDR/HDBridge.c -o .build/HDBridge.o
swiftc -O -module-cache-path .build/module-cache -import-objc-header SkywaveSDR/HDBridge.h SkywaveSDR/RadioError.swift SkywaveSDR/HDDecoder.swift SkywaveSDR/AudioBuffer.swift Tests/HDCheck/main.swift .build/HDBridge.o -o .build/hd-check
.build/hd-check
```

The test verifies digital synchronization, station metadata, program discovery, decoded audio, HD2 selection and 44.1 kHz live-rate burst buffering. A library path argument can be supplied to test the copy embedded in an app build.
