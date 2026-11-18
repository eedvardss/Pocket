# Pocket Lyrics integration

Reviewed upstream: https://github.com/EurFelux/Lyrisland at c8e11ad4121feca0ca81c29068f4848e5948f6e2.

## Included

The local Spotify playback approach and LRC parsing/binary-search timing approach are adapted into Pocket's own source. `Sources/Pocket/Lyrics/LyricsController.swift` owns the native SwiftUI overlay, typed AppleScript responses, fixed playback commands, one-second polling, interpolated timing, cancellation, and a bounded in-memory cache. `Sources/PocketCore/Lyrics.swift` owns parsing, matching, and HTTPS lookup. No downloaded upstream executable or build script was run.

The adapted code retains upstream GPL-3.0 attribution and a bundled copy of its license. Treat the derivative integration as GPL-3.0 when redistributing; copying source does not remove upstream licensing obligations.

## Network and data

Lyrics requests use only `https://lrclib.net/api/get` and `/api/search`. Album artwork additionally loads from `https://i.scdn.co`, using the artwork URL supplied locally by Spotify; other artwork hosts are rejected. Requests disclose song title, artist, and (for exact lookup) album and duration, plus ordinary connection metadata such as IP address. Redirects are refused. The session is ephemeral with no cookie store or persistent URL cache. Lyrics are cached only in memory (up to 32 tracks). No credentials, Spotify account tokens, files, or clipboard content are read by this feature.

The original providers include LRCLIB, Musixmatch, SodaMusic, NetEase, QQ Music and KuGou. Only LRCLIB was retained. No shortcut package, custom keyboard monitoring, upstream app lifecycle, extensive settings, onboarding, or upstream executable are included. This boundary applies to Lyrics; Pocket's existing download and conversion features retain their own dependencies and network behavior.

## Behavior

Select Lyrics to show/hide the top-of-screen island. The adapted upstream black attached shape has compact, expanded-context, and full scrolling modes. Click to expand, use the chevron to collapse, or right-click for mode, timing, and hide actions. The overlay stays visible across app switches by design. Closing it stops polling and cancels lookups. It does not run at startup. Spotify must be installed and running. macOS requires Automation permission for Pocket to access Spotify. Permission denial is shown in the overlay; enable permission and reopen Lyrics to retry. LRCLIB failure does not fall back to another provider. Strict title/artist/duration checks prefer no lyrics over lyrics from the wrong track; this reduces coverage for alternate metadata/versions. No lyrics database can guarantee perfectly matched timings.

## Verification and limits

Compiled with Pocket. Synthetic tests (`Tests/PocketCoreTests/CoreTests.swift`, `LyricsTests`) cover timestamp fractions, repeated timestamps, blank instrumental breaks, offsets, invalid seconds, binary-search boundaries, and title/artist/duration mismatches. No full upstream security audit is claimed; the small integrated source was reviewed separately for network endpoints, command construction and lifetime/cancellation behavior. Live Spotify sync requires user-granted Automation permission.

UI follow-up: live compact, expanded, and full layouts were inspected; Spotify artwork and active lyric highlighting displayed correctly. This matches the upstream core layout, but does not import its background themes, notch-wing geometry, or full settings suite.
