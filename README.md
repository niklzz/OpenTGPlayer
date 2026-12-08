# OpenTGPlayer

A music player for iOS whose library lives in your own private Telegram forum (a supergroup with topics).
Swift + SwiftUI + [TDLib](https://github.com/tdlib/td), iOS 16 or newer.

> **Alpha.** Expect bugs and missing pieces.

## How it works

The forum is the library and the app reads it:

- **A topic is an artist.** Inside it, each album is a photo **card** (the cover) captioned
  `Title · year` / `#tmalbum #tm_xxxxxx`. The album's tracks are audio replies to the card, captioned with the same `#tm_` id.
  Audio without a card goes to the artist's Singles.
- **A playlist topic** starts with a marker `Name` / `#tmplaylist #pl_xxxxxx`. The tracks follow in playlist order, one per message.
- Tracks carry a recording id `#tr_xxxxxxx`. The app uses it to decide what's already in the library.
- The **📥 Заказы** (orders) and **⚙ Сервис** (service) topics are for your server, which writes music into the forum.
  It isn't part of this repo. The app only posts text requests there (`#tmrequest` with iTunes catalog ids) and reads
  the server's reactions and heartbeat. Without a server the app is a player for whatever the forum holds.

The parser is `OpenTGPlayer/Library/ForumFormat.swift`, and its self-check is `Tests/ForumFormatCheck`.

## What it does

- Sign in to Telegram, pick the forum, sync artists → albums → tracks and playlist topics
- Stream from Telegram while it downloads, or keep songs offline
- Likes, playlists, mini and full player, lock screen and Control Center, background audio
- Catalog search (iTunes, Deezer) with 30-second previews and "add to library" requests
- Lyrics from LRCLIB and online artwork, each switchable off in Settings → Privacy

## Build

```sh
brew install cmake ninja gperf xcodegen
scripts/build-tdlib.sh            # TDLib + OpenSSL from pinned sources → build/TDLibFramework.xcframework
cp Config/Secrets.example.xcconfig Config/Secrets.xcconfig   # optional: your api_id/api_hash from my.telegram.org
xcodegen generate                 # the Xcode project is generated from project.yml
open OpenTGPlayer.xcodeproj
```

If `Secrets.xcconfig` has no keys, the app asks for an API ID and hash at first launch.
`scripts/build-tdlib.sh --device-only` skips the simulator slice. `--verify <executable>` checks the linked TDLib and OpenSSL versions.

Forum-format self-check:

```sh
swiftc OpenTGPlayer/Library/ForumFormat.swift Tests/ForumFormatCheck/main.swift -o /tmp/forumcheck && /tmp/forumcheck
```

**GitHub Actions → Build unsigned IPA (alpha)** builds an unsigned IPA on a Mac runner. It runs on demand or on a `v*` tag.
Sign the IPA with Sideloadly or AltStore to install it.

`scripts/pull-logs.sh <device>` copies the app's logs (`Library/Logs`) and crash reports from a paired iPhone.

## Credits and license

Grew out of [TeleMusic](https://github.com/abn3li/TeleMusic) by abn3li. GPL-3.0, see [LICENSE](LICENSE).
