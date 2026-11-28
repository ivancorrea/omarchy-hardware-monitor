#!/bin/bash
# Runs once when the plugin loads. Prints key=value lines naming the sysfs
# files the panel reads directly, so the shell never spawns a process to poll.

hwmon_named() {
  local h
  for h in /sys/class/hwmon/hwmon*; do
    [[ $(<"$h/name") == "$1" ]] && echo "$h"
  done
}

readable() { cat "$1" >/dev/null 2>&1; }

# CPU package temperature: Intel coretemp, AMD k10temp/zenpower, then thermal zones.
cpu=""
for h in $(hwmon_named coretemp); do
  for l in "$h"/temp*_label; do
    [[ $(<"$l") == Package* ]] && cpu=${l%_label}_input && break 2
  done
done
if [[ -z $cpu ]]; then
  for h in $(hwmon_named k10temp) $(hwmon_named zenpower); do
    for l in "$h"/temp*_label; do
      [[ $(<"$l") =~ ^(Tctl|Tdie)$ ]] && cpu=${l%_label}_input && break 2
    done
    [[ -r $h/temp1_input ]] && cpu=$h/temp1_input && break
  done
fi
if [[ -z $cpu ]]; then
  for z in /sys/class/thermal/thermal_zone*; do
    [[ $(<"$z/type") =~ ^(x86_pkg_temp|cpu|acpitz)$ ]] && cpu=$z/temp && break
  done
fi
[[ -n $cpu ]] && echo "cpu_temp=$cpu"

# DDR5 / DDR4 module sensors
for h in $(hwmon_named spd5118) $(hwmon_named jc42); do
  readable "$h/temp1_input" && echo "ram_temp=$h/temp1_input"
done

# First NVMe drive's composite temperature
for h in $(hwmon_named nvme); do
  readable "$h/temp1_input" && echo "nvme_temp=$h/temp1_input" && break
done

# Fans that actually report a speed
for f in /sys/class/hwmon/hwmon*/fan*_input; do
  [[ -e $f ]] && readable "$f" && echo "fan=$f"
done

# Discrete GPU: NVIDIA, or an AMD card with its own VRAM
for d in /sys/bus/pci/devices/*; do
  [[ $(<"$d/class") == 0x03* ]] || continue
  case $(<"$d/vendor") in
    0x10de)
      echo "gpu_vendor=nvidia"; echo "gpu_pci=$d"; break ;;
    0x1002)
      [[ -r $d/mem_info_vram_total ]] || continue
      (( $(<"$d/mem_info_vram_total") > 1073741824 )) || continue
      echo "gpu_vendor=amd"; echo "gpu_pci=$d"
      for h in "$d"/hwmon/hwmon*; do echo "gpu_hwmon=$h"; break; done
      break ;;
  esac
done
