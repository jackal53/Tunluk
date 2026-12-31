# Contributing to Tunluk

Bug reports, feature requests, and feedback are welcome in [Discussions](https://github.com/jackal53/Tunluk/discussions). Pull requests for code and translations are currently closed.

The notes below are for building and testing your own copy under the [GPLv3-only license](LICENSE).

## Build from source

Use an Apple Silicon Mac running macOS 13 or later. Install Xcode or the Command Line Tools with Swift 5.9 or later. From the repository root, build a development copy.

```sh
SIGN_ID=- bash scripts/build_app.sh
```

Quit any running copy of Tunluk before opening the new build.

```sh
open build/Tunluk.app
```

The build uses an ad hoc signature. macOS may ask you to grant [permissions](README.md#installation) again after rebuilding.

## Run tests

Run the Swift tests with full Xcode installed and selected.

```sh
swift test
```

Run the security checks with Python 3.9 or later.

```sh
python3 -B -m unittest discover -s security
```

Keep the app offline as described in the [network policy](security/NETWORK_POLICY.md). Use fictional names and data in tests and screenshots.

## Make a disk image

Building a DMG requires macOS SDK 27.3 or newer and an explicit signing choice. `SIGN_ID=-` gives an ad hoc signature; a certificate name uses that certificate.

```sh
SIGN_ID=- bash scripts/make_dmg.sh
```
