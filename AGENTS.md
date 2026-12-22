# KeyFlow

- The project is generated with XcodeGen: edit `project.yml`, not the `.xcodeproj`, and run `xcodegen generate` after adding or removing files.
- Identifiers are placeholders. Replace `com.example.keyflow` everywhere (including `group.com.example.keyflow`) and set `DEVELOPMENT_TEAM` in `project.yml`.
- `KeyFlowEngine` holds autocorrect, commands, settings and stores. `KeyFlowKeyboard` is the keyboard extension. `KeyFlowApp` is the companion app.
- Tests: build with `build-for-testing` for an iPhone simulator, then `-parallel-testing-enabled NO test-without-building`. `TypingHarness.swift` types on the real keyboard with a virtual clock.
- Install a Release build on a phone: Debug is noticeably slower to type on.
- `lexicon_en.txt` comes from hermitdave/FrequencyWords en_50k (CC BY-SA 4.0); `emoji_ordered.txt` from Unicode emoji-test.txt 15.1.

## Screen sizes

All iPhones are supported. Metrics live in `AppleKeyboardLayout` (`KeyFlowEngine/KeyboardLayout.swift`), in points:

- Portrait keys are 43 pt tall, or 45 pt on screens 414 pt and wider and on 375 × 812 pt ones (`keyHeight(screen:)`). Spacing and margins never change; key width follows from the screen.
- Home button iPhones report `needsInputModeSwitchKey`. They get a globe key, a bottom margin, and an inset sideways.
- Sideways, iOS already insets the keyboard on notched iPhones.

To adjust one:

1. Take a screenshot of Apple's keyboard and of KeyFlow on that phone, in the same field, and compare key positions in points. iOS adds its own strip above third-party keyboards.
2. Change `AppleKeyboardLayout` for that screen only, and add the phone and its measurements to `PhoneSizeTests.swift`.
3. Keep every point of the keyboard touchable: iOS drops touches on fully transparent pixels.
4. Run all tests. Fast typing must not lose letters.
