"""Compile the phone's APRS presentation against the linked Mac radio types.

The gallery never constructs the phone's app root, location provider, or
connection services. The only access changes expose two private detail types
and the adapter's review text and validation to the fixture.
"""

from pathlib import Path
import sys


def between(source, start, end=None):
    first = source.index(start)
    last = source.index(end, first) if end else len(source)
    return source[first:last]


def phone_view(name):
    source = Path("Shared", name + ".swift").read_text()
    # Select the production iOS branches, including the grouped inspector
    # in place of the Mac split view and the Mac-only minimum frame.
    return source.replace("#if os(macOS)", "#if false").replace("#if os(iOS)", "#if true")


def production():
    phone = Path("SkywaveRemote")
    relay = (phone / "RemoteAPRSView.swift").read_text()
    messages = (phone / "RemoteRadtelMessagesView.swift").read_text()
    layout = Path("Shared/APRSMessagesLayout.swift").read_text()
    # Use the linked native text fields. Inline navigation bar display mode
    # and keyboard capitalization remain guarded by os(iOS) on the Mac host.
    sections = between(layout, "@MainActor struct APRSMessagesLayout", "@MainActor struct APRSMessageComposerFields")
    review = between(layout, "@MainActor struct APRSMessageReviewPage")
    return "\n".join([
        "import Combine\nimport MapKit\nimport SwiftUI\n@testable import SkywaveSDR",
        between((phone / "RemoteAPRSModel.swift").read_text(),
                "@MainActor\nfinal class RemoteAPRSModel", "/// One foreground fix"),
        between(relay, "struct PhoneAPRSCallsign: View", "private enum APRSPhonePanel"),
        between(relay, "struct RemoteAPRSStationDetail: View"),
        "@MainActor " + between((phone / "PhoneAPRSISView.swift").read_text(),
                                "struct PhoneAPRSISStationDetail: View"),
        (phone / "RemoteRadtelServiceView.swift").read_text(),
        messages.replace("private func reviewPolicy", "func reviewPolicy")
                .replace("private func reviewProblem", "func reviewProblem"),
        sections.replace("#if os(macOS)", "#if false").replace("#elseif os(iOS)", "#elseif true"),
        review.replace("#if os(macOS)", "#if false"),
        phone_view("APRSReceptionInspectorView"),
        phone_view("APRSISWatchlistView"),
    ])


if __name__ == "__main__":
    Path(sys.argv[1], "APRSProduction.swift").write_text(production())
