# Call Status for Home Assistant

Local agents that publish a computer's call availability to Home Assistant. A computer is considered **in a call** when its microphone or camera is active.

| Platform | Agent | Home Assistant entity |
| --- | --- | --- |
| Windows | `windows/` | `sensor.work_pc_call_status` |
| macOS | `mac/` | `sensor.mac_call_status` |

## Home Assistant payload

Both agents use the Home Assistant REST state endpoint. The state is `on_call` when at least one device is active; otherwise it is `idle`.

```json
{
  "state": "on_call",
  "attributes": {
    "in_call": true,
    "microphone_in_use": true,
    "camera_in_use": true,
    "apps": ["microphone", "camera"]
  }
}
```

The macOS agent also includes `detection_mode: "device_in_use"`.

## Combined status

The repository includes the aggregate sensor at `home-assistant/call_status.yaml`. If your Home Assistant configuration does not already have a `template:` section, add this line to `configuration.yaml`:

```yaml
template: !include home-assistant/call_status.yaml
```

`binary_sensor.call_status` is `on` whenever either computer is using its microphone or camera.

If you already have a `template:` section, append the `- binary_sensor:` contents of `home-assistant/call_status.yaml` under that existing section instead of declaring `template:` again.

## Hall light automation

`home-assistant/hall_light_automation.yaml` contains an automation for `light.lr_hall_light`:

- When `binary_sensor.call_status` turns `on`, it sets the light to 50% with `rgbw_color: [255, 39, 0, 125]`.
- When the call status turns `off`, it turns the light off.

You can create the same automation in the Home Assistant UI by using the YAML editor and pasting the contents of that file.

## Security

Each local agent requires a Home Assistant long-lived access token. Store it only in the local configuration file; never commit or share it. If a token is exposed, revoke it in Home Assistant and create a replacement.

See [mac/README.md](mac/README.md) and [windows/README.md](windows/README.md) for platform-specific installation and behavior.
