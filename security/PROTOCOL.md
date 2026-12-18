# Tunluk release review

Review the precise source revision, built app and final disk image separately.
Use Python 3.9+, macOS developer tools and Gitleaks 8.30.1 on PATH.
Keep private UTF-8 patterns outside source control under the common Git
directory in info/preflight-deny. Each nonempty line is a Python bytes regex.
Use t: for text only, then optional i: for case-insensitive matching.
Never put personal names or unredacted reports in this repository.

0. Follow [NETWORK_POLICY.md](NETWORK_POLICY.md). Run
   python3 -B security/test_network_audit.py and python3 -B security/network_audit.py.
   An unexplained network finding stops the release.
1. Run python3 -B security/test_audit.py. Run swift test with full Xcode.
   Independently compile Sources/TunlukCore/PreviewGate.swift together with
   security/PreviewPrivacy.swift using swiftc and run the result.
2. Run bash scripts/preflight.sh after building. Review every BLOCK, including
   author metadata and comments. Scope is HEAD ancestry and nonignored working
   files. Other branches, tags, ignored files and remote copies require separate
   review before sharing. Do not publish the working directory or .git.
3. For a binary release run bash scripts/public_check.sh build/FILE.dmg
   against the final signed app in build and its signed, notarized, stapled DMG.
   The package check deliberately excludes source history. It does not publish.
   A local build is not release approval. Require a successful exit and review
   the signing identity, ticket and Gatekeeper on a clean Mac.
4. Manual privacy review using LINDDUN GO and OWASP TCASVS V1–V6.
   Inventory each data flow and owner, permissions, retention and deletion.
   Inspect visible credits, hidden content, identity linkage, images and EXIF,
   local preferences, logs, permissions and uninstall behavior. Repeat offline
   Presidio checks with locale rules and inventory embedded code separately
   with OSV. Neither check is included in the Python command.
5. Exercise switcher, search, placement, lock, rapid reopen and permission
   denial with synthetic windows. Watch app and helper network activity and
   local writes during onboarding and normal use. Verify no stale thumbnails,
   document titles or search text survive dismissal. Record skipped tests.
6. Keep a masked, dated report outside the repository. Stop distribution on
   any incomplete check or unexplained finding. Do not rewrite history or
   upload artifacts as part of this process.

References [OWASP TCASVS](https://github.com/OWASP/TCASVS),
[LINDDUN](https://linddun.org/go/), [Gitleaks](https://github.com/gitleaks/gitleaks).
