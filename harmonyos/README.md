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
- The Rust worker uses the same `whatsapp-rust` revision as ZapFast. Linking supports QR or a phone-number pairing code entered on the primary device. Text sessions are displayed in memory and messages are sent on user action.
- The SQLCipher session database uses a 32-byte key stored in HarmonyOS Asset Store. The pairing credential store persists across app restarts. The encrypted companion database retains up to 100 recent conversations and 250 text messages. On launch, WhatsAqq loads the local archive before connecting to WhatsApp and continues using the saved link. It displays saved conversations even while reconnecting. WhatsApp provides the initial history as part of linking. A previously linked session may need to link again to receive the bootstrap history if it was missed.
- Fastframe is modular. The phone build cross-compiles and uses `fastframe-log` v0.17.1 for panic records without payloads. Fastframe's egui shell, desktop notifications, and other desktop integrations remain with the desktop application. ArkUI implements the native UI boundary for this target.

The first device run should verify QR and pairing-code flows, incoming and outgoing text in a direct chat and a group, and session recovery after closing and reopening the app. Use a test account. WhatsApp treats third-party linked clients as unofficial.

## Local checks

```sh
cargo +stable fmt --manifest-path harmonyos/native/Cargo.toml --check
cargo +stable test --locked --manifest-path harmonyos/native/Cargo.toml
```
