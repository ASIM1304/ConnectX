# ConnectX (version 0.2)
Working now: register, log in, user list, real-time one-to-one chat, end-to-end encryption, disappearing messages, view-once photos/videos, documents up to 5 MB.

## Run the backend (needs Node.js 20.6+ and Docker Desktop)
    docker compose up -d
    cd backend
    cp .env.example .env      # then change JWT_SECRET
    npm install
    npm start
    npm test                  # in a second terminal

## Run the app (needs Flutter)
    cd mobile
    flutter pub get
    flutter run -d chrome     # or: -d windows, or an Android emulator
Register two users on two devices or windows and chat.

- Real phone: set Server to http://YOUR-LAPTOP-IP:5000 (same Wi-Fi).
- macOS: add com.apple.security.network.client to both .entitlements files.
- iOS builds need a Mac with Xcode.
- Local development only: use HTTPS and rate limiting before deploying.

## Upgrading from 0.1
The database changed. `docker compose down -v` erases the old test data, then `docker compose up -d`.

## Extra platform settings
- iOS: add NSCameraUsageDescription, NSMicrophoneUsageDescription (video sound) and NSPhotoLibraryUsageDescription to ios/Runner/Info.plist.
- macOS: add com.apple.security.files.user-selected.read-write to both .entitlements files.

## Limits of the encryption
Keys come from your password, so use a long one. There is no forward secrecy, and a forgotten password loses old messages. Compare safety codes to detect a swapped key. Get a security review before real users rely on it.
View once does not block screenshots. The disappearing timer starts when a message is sent.
