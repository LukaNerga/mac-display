# Development environment

Inspected on 2026-12-16 with `sw_vers`, `xcodebuild -version`, `swift --version`, `csrutil status`.

| | |
|---|---|
| Mac | Apple M2 (8 CPU, 10 GPU cores), 16 GB, built-in 2560x1664 display (1470x956 points) |
| macOS | 26.7.4 (25G429), arm64 |
| Xcode / SDK | 26.5 (17F42) / macOS 26.5 |
| Swift | 6.3.2 |
| SIP | enabled, and not touched |
| Code signing | no Apple certificate; `scripts/sign.sh` makes a local self-signed one |
| Installed for this project | cmake 4.5.1, pkgconf (Homebrew) |
| Already present and used | Homebrew openssl@3, Node, Docker Desktop (Linux builds and tests), Google Chrome (browser tests) |

BetterDisplay was running with its own virtual display during all tests. Both coexist.
