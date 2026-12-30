# Wi-Fi Surveyor

Compare the time it takes your iPhone to open a TCP connection from different rooms. Measure the same local device before and after moving a Wi-Fi access point. The app reports median and P90 connection time and failed attempts, with a history for each survey point.

## First survey

1. Join Wi-Fi. Pick a single device you control on this Wi-Fi subnet. A router or wired host with a known open TCP port is ideal. Find the router address under Settings → Wi-Fi → ⓘ. A router that serves a local HTTPS page may listen on 443.
2. Enter a site name, private IPv4 address, port and room. Give each network a distinct site name, even when router addresses match.
3. Tap **Measure 10 connections** near the router. Allow Local Network access. Hold the phone still until the run completes. If the service refuses the connection, check the port. If permission is denied, use Settings → Privacy & Security → Local Network.
4. Move to a new point, change only the room name and repeat. Shorter bars mean lower median times for that site and target. **Repeat here** starts a fresh reading at a saved point. History retains prior readings and individual attempt details.

## Measurement and limits

- A Wi-Fi path monitor and the current interface's IPv4 netmask restrict attempts to a single private on-link target. Self, subnet, broadcast and off-subnet addresses are rejected. There is no cellular fallback, address discovery, port scan, SSID lookup or location permission.
- After you start a run, the app opens one warm-up connection. A new site and target must succeed once in this session. That initial delay, including time waiting for Local Network permission, is excluded. After a successful check the app can still save a completely failed run at another point while the Wi-Fi path remains available.
- Ten sequential TCP connections follow, separated by 0.5 seconds. A monotonic clock measures the interval from starting each connection to Network.framework reporting ready. Each measured attempt has a 1.5-second deadline. The app closes each connection immediately and sends no application payload. The device may log connections.
- Median and nearest-rank P90 use successes only. Failures include timeout, refusal and unavailability. TCP retries can mask packet loss. Target load and iOS scheduling can affect timing. These measurements cannot establish RSSI, packet loss, throughput or the cause of a delay.
- A complete Wi-Fi disconnect or sending the app to the background discards an unfinished run. IPv6-only networks, routed targets and subnets with no usable peer addresses are unsupported.

## Privacy

The latest 300 runs are stored in a protected, backup-excluded directory on this iPhone. Each includes the site and room you type, device address, port, time and results. History supports individual deletion and clearing all saved data. No account, analytics, cloud sync or restricted entitlement is required.

## Build

Requires Xcode with the iOS SDK for the app. The offline tests need Swift and Python 3. They compile the Foundation model without the transport, feed synthetic results through it and check the project separately. No tests open a socket.

```sh
bash Scripts/test.sh
xcodebuild -project WiFiSurveyor.xcodeproj -scheme WiFiSurveyor \
  -configuration Release -destination 'generic/platform=iOS' \
  -derivedDataPath ../SurveyBuild -archivePath ../WiFiSurveyor.xcarchive \
  CODE_SIGNING_ALLOWED=NO CURRENT_PROJECT_VERSION=42 archive
```

The shared scheme targets iPhone on iOS 17 or later. To install a signed build, configure a development team and provision the bundle ID.

## Physical iPhone acceptance test

1. Verify no connection occurs at launch. With Wi-Fi disabled, measurement stays unavailable. With Wi-Fi on, enter your own iPhone's IPv4 address and confirm the app refuses to start connections.
2. On a controlled local network, choose a private on-link test server and open port. Deny Local Network permission and check the error. Enable permission and retry. On a stable path, require one warm-up and ten separate TCP connections, no application payload, ten outcomes and one saved reading. Compare the app's median and P90 with the successful samples shown in History.
3. Repeat in another room. Confirm two comparison rows. Retest the first room and require two rows and three historical readings. Change the site or port and confirm the old comparison rows disappear.
4. Stop the controlled listener after the first successful run and repeat without disconnecting Wi-Fi. Verify failed attempts remain visible and an all-failed run has no latency value. Cancel a run and send another into the background. Neither incomplete run should appear in History.
5. Relaunch, verify history, delete one reading, then clear all and relaunch. Require an empty history and no saved address.

## Apple references

[Network interface requirements](https://developer.apple.com/documentation/network/nwparameters/requiredinterfacetype) · [Connection states](https://developer.apple.com/documentation/network/nwconnection/state-swift.enum) · [Local network privacy](https://developer.apple.com/documentation/technotes/tn3179-understanding-local-network-privacy)
