# DynamicHelper — Dynamic Island for macOS

[Official website](https://jasonwu314159.github.io/DynamicHelper/) · [English](README.en.md) · [繁體中文｜Mac 動態島與 Windows 鍵鼠控制](README.zh-Hant.md)

DynamicHelper brings an iPhone-style Dynamic Island to your Mac. Hover at the top of the screen for media controls, clipboard history, and a drag-and-drop file shelf.

**Use your Mac keyboard and mouse to control a Windows PC.** With Universal Control and the Windows companion on the same local network, move your pointer across the screen edge to switch computers and share files and clipboard content.

Requires macOS 15 or later. [Download for Mac](https://github.com/JasonWu314159/DynamicHelper/releases/latest) · [Set up Mac-to-Windows control](#connect-a-windows-pc) · [Build from source](#build-and-run-on-mac)

## Features

| Feature | What you can do |
| --- | --- |
| Media and power | View Now Playing, control playback, see an audio visualizer, and check charging status. |
| CopyBook | Browse, pin, and paste clipboard history, including text, links, images, and files. |
| File shelf | Drop files onto the island for quick access, preview them with Quick Look, or share them via AirDrop. |
| Hardware dashboard | Check CPU, GPU, memory, disk, network, battery, and sensor readings. |
| Clock and agenda | Set a countdown and view upcoming Calendar events and Reminders after granting access. |
| Notification queue | Show selected app notifications on the island. The queue and message previews are opt-in. |
| Smart Assistant | Summarize, translate, explain text or code, and ask questions through Apple's on-device model. |
| Universal Control for Windows | Use your Mac keyboard and mouse on a Windows PC. Arrange the displays, move the pointer across the edge, and share files or clipboard content. |

## Build and run on Mac

The app target is macOS 15.0. Use Xcode 16.4 or newer. To build the on-device AI feature, use Xcode 26 or newer with the Foundation Models SDK. The feature requires macOS 26 or newer and enabled Apple Intelligence on a supported Mac.

```bash
git clone https://github.com/JasonWu314159/DynamicHelper.git
cd DynamicHelper
open DynamicHelper.xcodeproj
```

1. Select the **DynamicHelper** scheme and **My Mac** in Xcode. Let Xcode resolve the Swift packages.
2. If Xcode asks for signing, choose your team under **Signing & Capabilities** for the DynamicHelper target.
3. Run with **⌘R**. Use the menu bar icon to open settings.

Some features use private macOS APIs and may change behavior after a system update.

### Optional permissions

- **Universal Control for Windows** needs the input permissions shown in the Universal Control setup window.
- **Clock and agenda** asks for Calendar and Reminders access when you enable their respective views.
- **Audio visualizer** may prompt for system audio capture.
- **Notification queue** may require Full Disk Access to read system notifications. Message previews are off by default.

## Local agent integration

Under **Settings → Agent integration**, you can toggle task status and agent notifications separately, send a test notification, or copy setup instructions for any agent that can run commands on this Mac.

Codex users can optionally set up hooks for automatic status updates. Copy the configuration from settings, or generate it through the app executable. Change the path to match your app location.

```bash
dynamichelper="$HOME/Applications/DynamicHelper.app/Contents/MacOS/DynamicHelper"
"$dynamichelper" codex-hooks
```

Add the three generated hooks to `~/.codex/hooks.json`. Merge them into the existing `hooks` object if you already have hooks. Review and trust them in desktop Codex under **Settings → Hooks** or in the CLI with `/hooks`, then start a local task. Update the hook command path if you move the app.

The island automatically resolves the Agent's app icon (or accepts `--icon` with an app path, image path, or bundle ID) and shows **running** (spinning blue ring with white specular highlight), **waiting / command approval request** (pulsing amber ring), **ended** (green), and **interrupted** (orange-red) states. Ended and interrupted appear briefly. The hooks send turn identifiers and status. You can also report a task with an optional summary from the command line. The summary appears below the status when the island has room for text.

```bash
"$dynamichelper" task update Demo local demo-1 running "Processing data"
"$dynamichelper" task request Demo local demo-1 "Approval needed: git push"
"$dynamichelper" task update Demo local demo-1 running "Approved, continuing"
"$dynamichelper" task update Demo local demo-1 ended
```

Local agents can send a completion summary or reminder through the island's notification queue. The **Show local Agent notifications** toggle in DynamicHelper controls these separately from macOS notifications.

```bash
"$dynamichelper" notification send Codex "Task complete" "Layout checks and tests passed"
```

## Connect a Windows PC

1. Put both computers on the same trusted local network. Download and install the [DynamicBridge Windows x64 companion](https://github.com/JasonWu314159/DynamicBridge/releases/latest).
2. On the Mac, open Universal Control from the island or press **⌃⌥⌘U**. Select your PC. Enable pointer crossing and arrange the displays if you want to switch at a screen edge.
3. Press **⌥⌘Esc** or **⌃⌥⌘U** to return to the Mac while controlling Windows.

Use matching builds for the shared file shelf and CopyBook text sync. The current implementation can start syncing existing shelf items and recent CopyBook text as soon as the Windows client connects. Use this feature on a trusted LAN only, and keep its ports off the public internet.

## GitHub software updates

See [RELEASING.md](RELEASING.md) for signing setup and release packaging.

## License

DynamicHelper is developed for personal use. You may use, modify, and share it for non-commercial purposes.
