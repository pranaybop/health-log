# Replay the Trends dashboard response

Build the Debug app in an iPhone simulator. The launch arguments below use demo mode and fetch only the dashboard fixture from the Mac's loopback interface. The request carries no credentials. Other demo operations still use the bundled data or stay local.

1. From the repository root, serve the synthetic empty dashboard.

   ```sh
   python3 -m http.server 18765 --bind 127.0.0.1 --directory ios-app/ios/fixtures
   ```

2. In Proxyman, add a Reverse Proxy entry with local port 18766, remote host 127.0.0.1 and remote port 18765 (HTTP). Keep system proxying off. Launch the simulator app.

   ```sh
   xcrun simctl launch --terminate-running-process booted com.pranaybop.log -demo trends -section summary -demoDashboardPort 18766
   ```

3. The Summary shows **No trends yet**. Select the GET to `/functions/v1/log-dashboard` in Proxyman and add a Map Local rule with status 503, content type `application/json`, and body `{"error":"Fixture unavailable"}`. Relaunch to see **Couldn’t load trends**. Disable the rule and tap **Try again** to recover.
4. To exercise a populated response, select the bundled synthetic `ios-app/ios/screenshots/demo.json` in Map Local and return 200. Pull to refresh, then switch to 503 and refresh once more. The previous readings stay visible with their update time.

The simulator can also use port 18765 directly. The UI regression test supplies its own loopback server on an available port.

[Proxyman Reverse Proxy](https://proxyman.com/docs/advanced-features/reverse-proxy) · [Map Local](https://proxyman.com/docs/advanced-features/map-local)
