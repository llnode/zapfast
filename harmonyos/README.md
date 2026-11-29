# WhatsAqq for HarmonyOS

WhatsAqq is the experimental, phone-first HarmonyOS port of ZapFast. It runs as a companion to an existing WhatsApp account. The root ZapFast application and its desktop build remain the upstream desktop implementation.

## Build the phone HAP

Use the HarmonyOS command-line tools and SDK 26, Node.js, and a recent stable Rust toolchain with the OpenHarmony ARM64 target. The HAP declares API 12 as its minimum, but device compatibility is provisional until exercised on hardware.

```sh
rustup target add --toolchain stable aarch64-unknown-linux-ohos
RUSTUP_TOOLCHAIN=stable ./harmonyos/build-phone.sh
```

On macOS the script defaults to the Huawei command-line tools under `~/Library/Developer/HarmonyOS/command-line-tools`. Set `HARMONY_CLI_HOME`, `DEVECO_SDK_HOME`, or `JAVA_HOME` for other installations. The script prints the path of the unsigned HAP and uses a build cache outside this checkout. Set `WHATSAQQ_HAP_OUTPUT` to choose the output file.

For device testing, open the `harmonyos` project in DevEco Studio and configure a development signature and device profile for `io.github.llnode.whatsaqq`, or use the equivalent command-line signing tools. Keep signing credentials and device profiles local.

## Platform integration

- ArkUI renders the phone screens and handles input and page lifecycle. A small, in-process Node-API bridge carries session commands and snapshots. No WebView or background server is required.
- The Rust worker uses the same `whatsapp-rust` revision as ZapFast. Linking supports QR or a phone-number pairing code entered on the primary device. The app displays text and previews of supported media types, and sends text on user action.
- The SQLCipher session database uses a 32-byte key stored in HarmonyOS Asset Store. The pairing credential store persists across app restarts. The encrypted archive retains all supported conversations and messages received by the app. Conversation pages start at the latest 1,000 local messages and load earlier pages as the reader scrolls. On launch, WhatsAqq loads the local archive before connecting to WhatsApp and continues using the saved link. It displays saved conversations even while reconnecting. New links request an initial backfill using the SDK’s full-history registration profile. The primary device determines what is transferred. Existing links queue conversations without messages for background backfill. Approaching the oldest visible messages preloads the next page. Empty and short chats can also request a page from the primary phone as soon as they open. The primary phone determines which older messages are available to the companion.
- Conversation and group-member photos use WhatsApp preview pictures when available. The local archive keeps linked-device contact names and message receipts. Group message information shows confirmed member receipts. Archived conversations are available from the Chats screen.
- The phone uses five tabs for Updates, Calls, Communities, Chats, and the account. Chats supports unread, phone favorites, groups and encrypted local lists. The Calls tab shows synced records and does not initiate live calls.
- Removing a linked device hides the signed-out session without erasing its local archive. A new pairing makes and verifies an encrypted backup before it replaces an existing archive.
- Fastframe is modular. The phone build cross-compiles and uses `fastframe-log` v0.17.1 for panic records without payloads. Fastframe's egui shell, desktop notifications, and other desktop integrations remain with the desktop application. ArkUI implements the native UI boundary for this target.

The first device run should verify QR and pairing-code flows, incoming and outgoing text in a direct chat and a group, and session recovery after closing and reopening the app. Use a test account. WhatsApp treats third-party linked clients as unofficial.

## Local checks

```sh
cargo +stable fmt --manifest-path harmonyos/native/Cargo.toml --check
cargo +stable test --locked --manifest-path harmonyos/native/Cargo.toml
```
