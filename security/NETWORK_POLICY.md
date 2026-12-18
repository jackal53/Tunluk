# Zero network policy

Tunluk has no reason to use a network. The app must not open a connection,
listen on a port, resolve a name or send anything off the Mac.

## Not allowed at run time

Telemetry, analytics, tracking, advertising, remote error reports, update checks,
remote configuration, external APIs, HTTP, HTTPS, WebSocket, remote scripts, CDNs,
remote fonts or images, DNS lookups, local servers, and any hidden or indirect
connection made through a helper process.

## What is outside this policy

- Developer tools. Signing with a timestamp, notarization and stapling contact Apple
  from the developer's Mac. Nothing in the app does this.
- macOS itself. Gatekeeper, certificate checks and crash reports belong to the system.
  Tunluk neither starts nor controls them.
- Other apps. Tunluk can bring an app forward or open a System Settings page.

## How it is enforced

There is no entitlement that blocks the network here. App Sandbox is off because
controlling other apps' windows needs the Accessibility API, which does not work in a
sandboxed app. A missing network entitlement therefore proves nothing. The policy
rests on review of the source, the built app and its behavior.

1. `python3 -B security/network_audit.py` scans every tracked and new file and reports
   ignored files in the source folders. It runs offline and needs only Python. Add `--app build/Tunluk.app` for the built app.
   Each finding shows the file, line, risk and reason. Any finding stops the release.
2. `scripts/preflight.sh` scans the source and the built app. With a DMG argument it scans
   only the app and the DMG. `scripts/public_check.sh` scans all three.
3. `python3 -B security/test_network_audit.py` checks the scanner with synthetic samples.
4. The introduction loads one bundled file with a temporary WebKit store. Its content
   security policy blocks every connection, and no other address can be opened.

## Exceptions

Exceptions live in `security/network_audit.py`. Each one names a file, a rule, the exact
text, how many times it may occur, and why it makes no connection. A changed line, an
extra copy or an unused exception fails the scan. Never exempt a whole file. A new
exception needs a second reviewer.

## Run-time check before a release

Use a copy with its own name and bundle identifier. Never test on the installed app.
Run the copy under a rule that ends the process at its first network call:

    (version 1)
    (allow default)
    (deny network* (with send-signal SIGKILL))
    (allow network-outbound (literal "/private/var/run/syslog"))

Start it with `sandbox-exec -f FILE COPY.app/Contents/MacOS/NAME`. The one allowed path is
the local system log, which Apple's graphics library opens when WebKit starts. First
confirm that the rule ends a process that does connect. The rule does not cover the
separate WebKit processes, so watch those with `nettop -p PID` and `lsof -nP -i`.
Observe for at least 15 minutes and record which features were really used.

## Limits

The scan reads text. It cannot prove that deliberately disguised code is harmless, and it
cannot see command names assembled from pieces. It does not describe what macOS frameworks do internally. A clean scan is not a run-time
guarantee, and a quiet run only covers the features used during it.
