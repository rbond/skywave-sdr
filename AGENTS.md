# Skywave SDR

When adding or changing features in the macOS app, assess the impact on the iOS app (`SkywaveRemote`) as part of the same work. Review shared code, remote commands and data models, connection behavior, and the corresponding iOS user experience. Update affected iOS code and shared interfaces together, preserving compatibility where needed. Validate affected macOS and iOS targets when feasible, and explicitly report any iOS limitations or validation gaps. Full feature parity is not required unless requested; call out when a feature remains macOS-only and why.

When a feature adds, replaces, or removes a third-party radio package, helper, driver, or runtime, update the **Behind the Signal** inventory in `SkywaveSDR/RadioSoftwareCreditsView.swift` in the same change. Include the upstream project link, the Skywave feature name, and what the package does. Update the feature mapping when an existing package is used in a new part of Skywave. Follow existing build conditions for edition-specific packages.

## Local deliverables and installer retention

Save finished Skywave files for Bobby in the main checkout's Git-ignored `Deliverables/` folder by default, including when building in a temporary worktree. Use `Installers/<version>-build-<number>/` for Mac releases and `Baselines/`, `Documentation/`, `Recordings/`, `Design Mockups/` or `TestFlight/` for other outputs. Link to these final copies in chat. Keep temporary build files in `.build/` and leave the app's live data in its normal location.

1. Use `.build/releases/<version>-build-<number>/` for the current installer build. Keep both editions together. After verification, copy the finished DMGs, release notes, checksums, manifests and applicable signing and notarization records to the matching `Deliverables/Installers/` folder. Verify the copies with SHA-256.
2. Keep only the current completed installer build in `.build/releases/`. Once the new release is verified, retire older completed build directories. Preserve any unique release files in their matching deliverables folders before removing verified duplicates. If files conflict or verification fails, retain the originals and report the issue.
3. Preserve installer history in `Deliverables/`. Leave active builds, pending notarizations, shared tools, caches and unrelated build outputs alone.
