# KeyFlow

A replacement keyboard for iPhone that fixes more of your typos, understands the sentence you're writing, and does small jobs without leaving the text field.

**Works on every iPhone with iOS 17 or later**, from the SE to the Pro Max, upright and sideways. Keys follow the size and position of Apple's keyboard on each screen.

| Autocorrect | Slide to type | Commands |
|:---:|:---:|:---:|
| ![Typos being corrected while typing](docs/media/autocorrect.gif) | ![Sliding across keys to write a sentence](docs/media/slide.gif) | ![Typing slash until dec 25 and getting the number of days](docs/media/commands.gif) |

| Smart Reply | Conversions and dates | Clipboard |
|:---:|:---:|:---:|
| ![Three suggested replies to a message](docs/media/smart-reply.gif) | ![10 miles gets its value in km, in 3 days becomes a date](docs/media/convert.gif) | ![Clipboard history](docs/media/clipboard.png) |

<sub>Recorded from the real keyboard code, driven by simulated fingers in a mock text field. Waiting time is shortened.</sub>

## Contents

- **Features:** [Autocorrect](#autocorrect) · [Predictions](#predictions) · [Typing and gestures](#typing-and-gestures) · [Commands](#commands) · [Smart suggestions](#smart-suggestions) · [Writing tools](#writing-tools) · [Clipboard and snippets](#clipboard-and-snippets) · [AutoFill and codes](#autofill-and-codes) · [Emoji, music and numbers](#emoji-music-and-numbers) · [Look and layout](#look-and-layout) · [The app](#the-app)
- [Privacy](#privacy) · [Supported iPhones](#supported-iphones) · [Install](#install) · [Credits](#credits)

## Features

### Autocorrect

**Smarter fixes**
- Judges typos by how close your taps were to each key, not just by spelling
- Reads the sentence: by/buy, no/know, there/their, to/too, of/off
- Goes back to the previous word when the next one makes the right choice clear
- Moves a space that landed in the wrong place (`ont he` → on the, `tomor row` → tomorrow, `goi g` → going) and splits words that ran together (`isnotfixing` → is not fixing)
- Catches doubled and left-out letters, missing apostrophes, and numbers hit instead of letters (`2ater` → water)

**Stays out of your way**
- Leaves a word alone once you've fixed it yourself, and never corrects pasted text
- Keeps names, slang and shorthand (lol, idk, gpu)
- One tap to undo, and it remembers what you undid
- Turns itself off in fields where you keep undoing it

**Adapts to you**
- Learns where you tap, the words you use and the fixes you make by hand
- Conservative, Balanced and Turbo strengths
- Optional sentence proofreading with Apple Intelligence

### Predictions
- Next words and phrases that learn from your typing
- Your contacts' names and your iOS text replacements are included
- Emoji suggestions for the word you're typing

### Typing and gestures

| Do this | To |
|---|---|
| Slide across letters | Write a word, including contractions, names and your own words |
| Pull down on a key | Type its number |
| Hold a letter | Pick a symbol or accent |
| Hold the space bar | Move the cursor; tap with a second finger to select |
| Slide left from Delete | Remove whole words; slide back to restore them |
| Swipe left or right on Shift | Undo or redo |
| Shake | Undo |
| Double-tap or triple-tap space | Type a period or a question mark |

Lists continue by themselves: press return and the next bullet or number appears.

### Commands

Type `/` to see them all in the bar.

| Group | Command | What you get |
|---|---|---|
| **Math** | `/calc 75x1.07` | 80.25 |
| | `/tip 85 20% 4` | Tip and total, split four ways |
| | `/convert 60mph kph` | 96.56 kph |
| **Dates and time** | `/date`, `/date +3` | Today's date, or the date in 3 days |
| | `/until dec 25` | Days left |
| | `/time`, `/in tokyo` | The time here, or in another city |
| **Choices** | `/pick pizza, tacos` | One of them |
| | `/roll 20`, `/coin` | Dice and coin flip |
| **Text** | `/len` | Length of your text |
| | `/pass 16`, `/uuid` | A random password or ID |
| | `/shrug`, `/lenny`, `/flip` | ¯\\\_(ツ)\_/¯ and friends |

You can also end math or a unit with `=`, like `75*1.07=` or `72f=`.

### Smart suggestions

They show up as you type, and nothing changes until you tap one.

- **Units:** `72f`, `10 miles` and `180 lbs` offer the converted value
- **Dates:** "tomorrow", "next friday" and "in 3 days" offer the date
- **Formatting:** phone numbers and street addresses

### Writing tools

| With Apple Intelligence | On every iPhone |
|---|---|
| **Smart Reply:** copy a message, get up to three answers | **Fix Typos** |
| **Translate** to and from English, Spanish, French, German, Italian, Portuguese, Japanese, Korean and Chinese | **Clean Text** |
| **Rewrite** as Proofread, Casual, Professional, Concise or Friendly | **Bullet List** and **Title Case** |
| **My Voice**, which follows how you write | **Bold, italic** and other styles for selected text |

### Clipboard and snippets
- Clipboard history with pins
- What you copied sits in the bar: long text on two lines, links as site and page. Hold it to read all of it.
- A paste button when a field is empty
- Hold the clipboard button to copy or paste right away
- Tracking tags are removed from links you paste
- Snippets with fill-ins such as `{date}`, `{clipboard}` and `{name}`

### AutoFill and codes
- One-tap verification codes from text you copied; hold to clear
- Hands over to Apple's keyboard in code fields, so iOS can fill the code
- Your name, email, phone and address in matching fields
- Saved Hide My Email addresses

### Emoji, music and numbers
- **Emoji:** search on the full keyboard, and hold a suggested emoji to change the default for that word
- **Now Playing:** tap the song to insert it as a clean search, or hold it for only the title or the artist, or to hide it
- **Number pad:** full size, with math

| Emoji | Number pad |
|:---:|:---:|
| <img src="docs/media/emoji.png" width="360" alt="Emoji picker"> | <img src="docs/media/numpad.png" width="360" alt="Number pad"> |

### Look and layout
- Matches Apple's keyboard by default, in light and dark, with 11 more themes
- One-handed mode, optional number row and three heights
- Layouts that change for web, email, search and number fields
- Haptics and key sounds

### The app
- Typing speed, streak, best day and words per day
- A map of where you tap and which keys you miss
- Settings for nearly everything above

<img src="docs/media/app-stats.png" width="300" alt="Typing stats with sample data">

<sub>Sample data.</sub>

## Privacy

KeyFlow has no server, no account and no analytics, and its code makes no network requests. What it learns stays on your iPhone, and the stats only keep counts. AI features use Apple's on-device model. Full Access is needed for clipboard history, haptics and sharing what it learns with the app.

## Supported iPhones

![The keyboard on an iPhone SE, 17e and 17 Pro Max](docs/media/sizes.png)

| Screen | Examples |
|---|---|
| Home button | SE (2nd and 3rd generation) |
| Standard and mini | XS, 11 Pro, 12 to 17, 12 and 13 mini, 16e, 17e |
| Pro | 14 Pro to 18 Pro |
| Large | 11, XS Max, Air, Plus and Pro Max models |

On Home button iPhones, KeyFlow adds its own globe key, because iOS doesn't show one there.

**How it was tested:** daily use on an iPhone 18 Pro, simulators of the SE, 13 mini, 17e, 17 Pro and 17 Pro Max, and automated typing tests at 11 screen sizes, upright and sideways. If something looks off on yours, open the project in your coding agent and ask it to compare the key positions with Apple's keyboard. [AGENTS.md](AGENTS.md) tells it how.

## Install

There's no App Store version, so you build it yourself. You need a Mac with Xcode, [XcodeGen](https://github.com/yonaskolb/XcodeGen) and an Apple Account (a free one works, but the app then has to be reinstalled every 7 days). KeyFlow targets iOS 17 or later; the Apple Intelligence features need iOS 26 or later.

1. Clone this repository.
2. Replace `com.example.keyflow` with your own identifier everywhere, including the App Group in `KeyFlowEngine/KeyFlowSettings.swift`. Put your team ID in `project.yml`.
3. Run `xcodegen generate` and open `KeyFlow.xcodeproj`.
4. Choose your iPhone, set the build configuration to Release, and run.
5. On the iPhone, go to Settings > General > Keyboard > Keyboards > Add New Keyboard and choose KeyFlow. Then tap it and turn on Allow Full Access.

## Credits

- Word frequencies: [FrequencyWords](https://github.com/hermitdave/FrequencyWords) by Hermit Dave, CC BY-SA 4.0
- Emoji list: Unicode `emoji-test.txt` 15.1

## License

KeyFlow's code is under the [MIT License](LICENSE). The word frequencies and the emoji list keep their own licenses (see Credits).
