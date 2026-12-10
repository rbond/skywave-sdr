# Phone and Bluetooth Messages layout checks

```sh
SKYWAVE_DERIVED_DATA=.build/APRSMapImprovements-Mac zsh Tests/APRSPhoneMessagesLayoutCheck/run.sh
```

Build the Mac Debug target first. The fixture passes 46 assertions, compiles the unchanged production-owned Bluetooth and iPhone view bodies with private predicate access, and links the actual shared layout, conversation components and engines. It verifies source review/lifecycle guards, relay token consumption and normal 320-point section order using OCR. Dark/accessibility renders are captured for visual inspection; OCR was unreliable for those dark images. Radio/inbox fixtures use isolated preferences and fake transports. The Mac host ignores the iPhone-only keyboard capitalization modifier; keyboard behavior, native phone sheet sizing, touch, VoiceOver and Send gestures require device testing. No physical radio, RF, public traffic, GPS, Keychain or installed-app restart.
