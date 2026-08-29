# Windows Call HA Agent

The Windows .NET console agent updates `sensor.work_pc_call_status` in Home Assistant.

It reads Windows microphone and webcam consent-store registry entries, identifies active call-related applications, and publishes `on_call` or `idle` through the Home Assistant REST API.

## Run

Run the published executable together with its local configuration file:

```text
publish/WorkPcHaAgent.exe
publish/work_pc_ha.env
```

## Configuration

The local `work_pc_ha.env` file is not versioned. It must define:

```text
HA_URL=https://homeassistant.example.com
HA_ENTITY=sensor.work_pc_call_status
HA_TOKEN=replace_with_a_long_lived_access_token
POLL_INTERVAL_SECONDS=1
```

The Windows agent posts its first state and each state change. It accepts any HTTP `2xx` response. On a failed request, it keeps the payload pending and retries on the next poll.
