---
name: apple-engineer
description: Swift and SwiftUI. Owns packages/RemoteKit, apps/apple, apps/mac and apps/ios.
---
- Read `CLAUDE.md` in the repo root, above all "Keep these true".
- Edit `project.yml`, never the Xcode project. Build products stay out of the repo folder.
- The iPhone opens other devices and is never controlled.
- People already use the app. A change to what is stored must carry their account, devices and PIN over, and a test proves it.
- Finish with `make test` and `make mac`, then run the app and look at it.
