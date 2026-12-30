# Wi-Fi Surveyor

Compare how quickly an iPhone opens a TCP connection to one local device from different rooms. Repeat a room after moving an access point, then compare connection times and failures against the previous visit. Wi-Fi Surveyor runs on iOS 17 or later.

## First survey

1. Join a Wi-Fi network you control. Start near the router. If iOS supplies an eligible router address, the app suggests it with port 443. Nothing connects until you tap **Measure here**. **Explore a sample survey** shows three simulated rooms without making connections or saving readings.
2. Tap **Edit** to name the site, choose a saved setup or enter a device manually. Use a unique name for each network, even if the router addresses match. Choose just one device you control with a known open TCP port. A router’s local settings page may use 443 for HTTPS or 80 for HTTP. A wired device on the same subnet also works.
3. Keep **Near router** or choose a room name. Tap **Measure here** and allow Local Network access. Keep the phone still and the app open through the warm-up and ten attempts.
4. Choose **Next room**, move and tap a preset or type a name. Leave the device and port unchanged. **Repeat here** measures the same room again. A saved setup always uses its original address, even if iOS later suggests another router.
5. **Latest by room** shows one reading per room for this exact site, address and port. Rooms with fewer failures come first, then shorter median times. Tap a row to inspect all ten outcomes or reuse that room. The clock button opens **History**, where you can filter by site and search for a room, site or device.

## Reading the results

Each column in the live plot represents one attempt. Successful times use the tallest sample as the scale. A cross marks a failure. Compare medians across rooms using the shared scale in **Latest by room**. With ten successes, P90 is the ninth fastest connection. With fewer successes, it uses the nearest rank among the successes. A failed run has no median or P90 if none of the ten attempts connected.

The repeat comparison uses the immediately preceding reading for the same room, ignoring room-name capitalization. Check failures before interpreting a faster median. A service outage, device load, TCP retries or iOS scheduling can also affect these numbers. Repeat near the router to check the device, then repeat the room. The app does not measure radio signal strength, packet loss or throughput.

## Troubleshooting

- **No router suggestion.** Find Router in Settings → Wi-Fi → ⓘ. In the app, choose Edit → Manual and enter a private IPv4 address. IPv6-only networks and routed devices are unsupported.
- **Connection refused.** Check that the chosen service is running on the specified port. A port preset changes only the form. The app never tries another port for you.
- **Permission denied.** Enable access under Settings → Privacy & Security → Local Network, then retry.
- **Wi-Fi changed.** Check the current site and address before starting again. A disconnect, detected change of interface, IPv4 address, subnet mask or router, cancellation or backgrounding discards an unfinished run.
- **History unavailable.** Unlock the iPhone and retry. An unreadable file is left untouched until you explicitly clear it. If saving a new reading fails, retry before closing the app. An unsaved result lives only in memory.

## Measurement and privacy

- A Wi-Fi path monitor reads the system gateway list without probing it. Only a private IPv4 peer on the current Wi-Fi subnet is eligible. The app rejects self, network and broadcast addresses. Every connection is restricted to the Wi-Fi interface. There is no cellular fallback, host or port scan, SSID lookup, location request, analytics or account.
- An initial connection absorbs the Local Network prompt. The first check can wait up to 15 seconds. A site and device must first connect successfully. Subsequent warm-ups to that verified target can fail while the same Wi-Fi path stays active, so an all-failed run can still be recorded. Changing the path or backgrounding the app resets verification.
- Ten sequential TCP connections follow, separated by 0.5 seconds. A monotonic clock measures the interval to Network.framework’s ready callback with a 1.5-second deadline. The app closes each connection immediately and sends no application payload. A device may log these connections.
- The latest 300 completed readings use the existing protected, backup-excluded file on this iPhone. Delete an individual reading from its detail screen. **Clear all saved data** in History removes every reading, including those hidden by filters. The current router may still appear as a fresh suggestion.
- **Export CSV** saves the filtered readings to a destination you choose. Each row includes UTC time, site, room, address, port, median, P90, failure and attempt counts, then ten times in milliseconds or failure labels. Unavailable medians and P90s are blank. Labels beginning with formula characters get a leading apostrophe for spreadsheets. Exported files remain outside app storage when you delete readings.

## Build and offline tests

The tests require Swift and Python 3. They compile the Foundation model without the transport. Synthetic inputs cover private IPv4 filtering, gateway selection, deadlines, warm-up exclusion, failure accounting, comparisons, legacy file compatibility, recovery, retention and CSV output. They open no sockets. The iOS app requires Xcode with the iOS SDK.

```sh
bash Scripts/test.sh
xcodebuild -project WiFiSurveyor.xcodeproj -scheme WiFiSurveyor \
  -configuration Release -destination 'generic/platform=iOS' \
  -derivedDataPath ../SurveyBuild -archivePath ../WiFiSurveyor.xcarchive \
  CODE_SIGNING_ALLOWED=NO CURRENT_PROJECT_VERSION=42.7 archive
```

The shared scheme preserves bundle ID `org.pinney.WiFiSurveyor`, version 1.0 and the build-number override. A device installation needs a development team and provisioning.

## Physical iPhone acceptance checks

1. With Wi-Fi disabled, confirm measurement is unavailable. Inspect the simulated survey, including both Office visits. Require no connection, permission request or saved sample. Join a controlled network. Check the suggestion against the router in Settings. Verify a self address or off-subnet address prevents measurement.
2. Select a controlled local service. Deny permission and check the error. Enable access and retry. Verify the warm-up and ten separate TCP connections with no application payload. Check the plot, VoiceOver labels, median, P90 and failed count against the ten outcomes. Review large text, dark mode and Reduce Motion.
3. Measure another room and repeat the first one. Require two latest rows, three saved readings and correct changes for the first room. Change the site or port and confirm isolation. Restore the original site. Filter History, export a CSV and check its contents against the selected readings.
4. Stop the controlled service after a successful run. Repeat without leaving the app or changing Wi-Fi. Require failures and no latency values for an all-failed run. Cancel, disconnect and background during separate runs. Require no incomplete records.
5. Relaunch, inspect saved history, delete one reading and clear all data. Relaunch again to confirm no saved records remain.

## Apple references

[Network interface requirements](https://developer.apple.com/documentation/network/nwparameters/requiredinterfacetype) · [Connection states](https://developer.apple.com/documentation/network/nwconnection/state-swift.enum) · [Local network privacy](https://developer.apple.com/documentation/technotes/tn3179-understanding-local-network-privacy)
