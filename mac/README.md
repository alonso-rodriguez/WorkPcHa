# Mac Call HA Agent

`MacCallHaAgent.app` runs in the macOS menu bar as `Call` and updates `sensor.mac_call_status` in Home Assistant.

## Detection

The agent does not inspect browser tabs or application names. It observes the global device-running state exposed by macOS:

- Microphone: CoreAudio `kAudioDevicePropertyDeviceIsRunningSomewhere` for the default input device.
- Camera: CoreMediaIO `kCMIODevicePropertyDeviceIsRunningSomewhere` for connected camera devices.

This produces these Home Assistant attributes:

| Device activity | State | Attributes |
| --- | --- | --- |
| Neither device active | `idle` | `in_call: false`, `microphone_in_use: false`, `camera_in_use: false` |
| Microphone active | `on_call` | `microphone_in_use: true` |
| Camera active | `on_call` | `camera_in_use: true` |
| Both active | `on_call` | Both values are `true` |

The Settings status line displays the current state, active devices, Wi-Fi SSID, and most recent Home Assistant response. Example:

```text
Sent on_call to Home Assistant. Devices in use: microphone, camera. Last response: HTTP 200. Wi-Fi: Batcave.
```

## Install or update

From the repository root:

```sh
cd mac
./scripts/install.sh
```

The installer builds the app, installs it to `~/Applications/MacCallHaAgent.app`, and creates this LaunchAgent:

```text
~/Library/LaunchAgents/com.techaldia.mac-call-ha-agent.plist
```

The LaunchAgent uses `RunAtLoad`, so it starts at macOS login. It deliberately does **not** use `KeepAlive`: choosing **Quit** from the `Call` menu stops the agent until the next login or manual launch.

## Configure

Open `Call` in the menu bar and select **Settings...**.

| Setting | Meaning |
| --- | --- |
| Home Assistant URL | Base URL only, for example `http://10.0.2.200:8123`. Do not add `/api/states`. |
| Entity | Defaults to `sensor.mac_call_status`. |
| Token | Home Assistant long-lived access token. Use the adjacent **Paste** button if needed. |
| Allowed Wi-Fi SSID | Exact Wi-Fi name that permits outbound updates. **Use Current Wi-Fi** fills it automatically. |
| Poll interval | Device check interval in seconds. Default: `5`. |
| Heartbeat | Maximum time between successful updates in seconds. Default: `300`. |

Press **Save** after changing any value. Configuration is stored locally at:

```text
~/Library/Application Support/MacCallHaAgent/mac_call_ha.env
```

## Delivery rules

- The agent sends only when the current Wi-Fi SSID exactly matches `ALLOWED_SSID`.
- If macOS cannot read the SSID, it sends nothing. Enable Location Services for the app in macOS System Settings.
- A change from `idle` to `on_call`, or vice versa, is sent immediately on the next poll.
- Unchanged state is resent after the configured heartbeat interval.
- A response is successful when Home Assistant returns any HTTP `2xx` status.
- On a failed request, the agent retries up to 10 times with one second between attempts. The payload is marked as sent only after a successful response.

## Test procedure

1. Connect to the configured Wi-Fi network.
2. Open `Call > Settings...` and confirm the status shows the expected SSID.
3. Start a call, or otherwise activate the microphone or camera.
4. Confirm Settings reports `on_call` and the active device list.
5. Verify `sensor.mac_call_status` in Home Assistant has the same state and attributes.
6. Stop the call and verify the state returns to `idle`.

The agent observes device activity only. It does not record or transmit audio or video.
