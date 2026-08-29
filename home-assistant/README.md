# Home Assistant configuration

## Entities

| Entity | Source | Meaning |
| --- | --- | --- |
| `sensor.work_pc_call_status` | Windows agent | Windows microphone or camera activity. |
| `sensor.mac_call_status` | Mac agent | macOS microphone or camera activity. |
| `binary_sensor.call_status` | `call_status.yaml` | `on` when either computer reports `on_call`. |

## Aggregate call status

`call_status.yaml` is a template include file. It creates `binary_sensor.call_status` with these attributes:

- `windows_in_call`
- `mac_in_call`

Place its contents under the Home Assistant `template:` integration. Do not declare `template:` twice in `configuration.yaml`.

## Hall light

`hall_light_automation.yaml` is intended for a UI-created automation. It watches `binary_sensor.call_status` and controls `light.lr_hall_light`.

| Call Status | Light action |
| --- | --- |
| `on` | Turn on at 50% brightness with `rgbw_color: [255, 39, 0, 125]`. |
| `off` | Turn off. |

The automation uses `mode: restart`, so a rapid state change always applies the latest state.
