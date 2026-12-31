# Tracker

Private, local-first iPhone diary for food, activity, pills and goals. SwiftUI app (iOS 17+), Ukrainian first, English second.

- Rules and layout: `docs/ARCHITECTURE.md`. Read it before changing code.
- Product spec: `Tracker-Claude-Kit/`. Status and remaining work: `PROGRESS.md`.
- Check everything: `scripts/verify.sh`. Fast domain loop: `swift test --package-path Packages/TrackerKit`.
- Never commit personal profile values, real diary data, `Config/Local.xcconfig` or `.env`.
