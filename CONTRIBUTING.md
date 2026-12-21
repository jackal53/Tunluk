# Contributing to Tunluk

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

## Submit a change

1. Create a branch in your fork or a working copy you can push to.
2. Make a focused change and add a regression test when fixing a bug.
3. Open a pull request describing the change, your macOS version, the tests you ran and any impact on permissions or stored data.

Contributions use the same [GPLv3-only license](LICENSE) as Tunluk.
