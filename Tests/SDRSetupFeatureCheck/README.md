# SDR Setup feature checks

Run `zsh Tests/SDRSetupFeatureCheck/run.sh` from the repository root.

The Foundation-only checks cover receiver-family and known-HF differences,
single-RTL restrictions for GNSS/GOES, ATSC receiver/edition boundaries, and
unique, populated navigation groups. They also resolve every advertised
destination against the app's actual window declarations in both compilation
editions, so a launcher cannot silently point to an absent window.

The checks open no windows, radio connections, decoder processes or network
connections. Physical reception and destination-screen controls keep their
existing validation paths.
