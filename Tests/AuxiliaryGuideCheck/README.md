# AUXFOG offline reader checks

Run `sh Tests/AuxiliaryGuideCheck/run.sh`. The suite creates text PDFs with Core Graphics/Core Text in a temporary directory, uses production PDFKit validation and the production store, and checks bounded input, encrypted/truncated/non-PDF rejection, atomic storage failure, offline reopen, named bookmarks and reading position, per-PDF state across replacement/removal/reimport, search/page matching and cancellation, invalid cache paths, tamper detection and recovery. It neither changes the user's library nor opens a preview app.

If `.build/auxfog-check/AUXFOG-official.pdf` exists, the suite also validates the real CISA document, searches its text and renders its original cover to `.build/auxfog-check/official-cover.png` without opening a window. Pass `--live-download` to exercise the production URLSession download against CISA using a temporary store; this requires network access. The URL and June 2016 edition are displayed explicitly in the app. The PDF is not bundled or automatically downloaded.

Manual checks on Mac:

1. Open Emcom → AUXFOG Field Guide. Download the official PDF, cancel a download, and verify import can recover a browser-downloaded PDF if CISA rejects a request.
2. Browse the embedded contents, jump by physical PDF page number, search for `antenna`, select a hit and inspect the highlighted text. Check fit/zoom and resize the window.
3. Name a bookmark, close/reopen the window and app, and verify the PDF, page and bookmark work without internet.
4. Export/share and confirm the original PDF is unchanged. Import another edition: its reading state should start independently, and importing the original copy should restore its own bookmark.
5. Remove the offline copy, then re-download/import it; bookmark metadata should survive. Failed downloads/imports must leave a working existing copy available.

This feature is Mac-only by the owner's request; SkywaveRemote and shared remote commands/models are unchanged. No new third-party runtime was introduced; the reader reuses Apple's PDFKit. The Behind the Signal inventory identifies CISA as the content source.
