# Hardware Monitor for Omarchy

A bar widget for [Omarchy](https://omarchy.org) that shows the CPU temperature in the bar and opens a panel with CPU, GPU, memory, storage and fan readings.

![Hardware Monitor panel](screenshots/panel-v1.1.png)

## What it shows

- **Bar:** a chip icon with the CPU package temperature, updated every 5 seconds. It turns the theme's alert color at 85 °C.
- **Panel** (click the icon), updated every 2 seconds while open:
  - **CPU:** usage with a bar, temperature, average frequency
  - **GPU:** usage, temperature, VRAM and power draw, for NVIDIA cards and AMD cards with dedicated VRAM
  - **Memory:** RAM in use with a bar, swap, and the hottest memory module's temperature on DDR5/DDR4 machines that expose it
  - **Storage:** used and free space on `/` (and `/home` when it is a separate filesystem), NVMe temperature
  - **Fans:** speed of every fan the kernel reports

A section only appears when the machine has the sensor for it. Temperatures change color as they get warm.

## Laptop GPUs and battery

On hybrid laptops the NVIDIA GPU sleeps when idle (runtime D3), and asking it for readings wakes it up. The monitor never does that. It checks the GPU's power state first and only queries it when the panel is open *and* the GPU is already awake, for example because a game, an external monitor or a heavy app is using it. While it sleeps, the panel shows that it is sleeping. AMD cards are handled the same way.

## Low overhead

All readings come straight from `/proc` and sysfs files, which a small script (`discover.sh`) finds once when the widget loads. Updating the bar never starts a process. While the panel is open the widget runs `df` every 10 seconds for disk space, and `nvidia-smi` only when the NVIDIA GPU is awake.

## Supported hardware

| Sensor | Source |
|---|---|
| CPU temperature | Intel `coretemp` (package), AMD `k10temp` / `zenpower` (Tctl/Tdie), or a thermal zone as a fallback |
| GPU | NVIDIA via `nvidia-smi`; AMD via the `amdgpu` sysfs files |
| Memory temperature | `spd5118` (DDR5) and `jc42` (DDR4) |
| Storage temperature | the first NVMe drive |
| Fans | any `fan*_input` that reports a speed |

Tested on a Lenovo Legion 5 (Intel Arrow Lake + RTX 5070). Reports and fixes for other hardware are welcome.

## Install

```bash
omarchy plugin add https://github.com/ivancorrea/omarchy-hardware-monitor.git --enable
```

Move it on the bar like any other widget, for example next to Bluetooth:

```bash
omarchy bar move ivancorrea.hardware-monitor --before omarchy.bluetooth
```

## Translations

Strings live in `i18n/<language>.json`, one file per Omarchy language code. English, Spanish and Brazilian Portuguese are included, and the widget follows the language picked in Omarchy under Setup > Language. To add a language, copy `i18n/en.json` and translate the values.

## License

MIT. See [LICENSE](LICENSE).
