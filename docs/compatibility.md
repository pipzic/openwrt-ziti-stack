# Routers

The packages are built for `aarch64_cortex-a53`, for every OpenWrt 25.12 release listed in `RELEASES` of [`versions.env`](../versions.env). Use the newest release. The packages for older ones stay available.

The routers below have official OpenWrt images for `mediatek/filogic`, the target that the packages are built with. For other models look at the [OpenWrt firmware selector](https://firmware-selector.openwrt.org/). The hardware data comes from second-hand sources and can differ between revisions.

| Router | SoC | RAM | Tested on a live router |
|---|---|---|---|
| Cudy WR3000P v1 | MT7981B | 512 MB | Yes, OpenWrt 25.12.6 |
| Cudy WR3000P v1 (OpenWrt U-Boot layout) | MT7981B | 512 MB | Yes, same hardware as the WR3000P v1 |
| Cudy TR3000 v1 | MT7981B | 512 MB | Not yet; same SoC and RAM as the WR3000P |
| GL.iNet GL-MT3000 | MT7981B | 512 MB | Not yet; same SoC and RAM as the WR3000P |
| OpenWrt One | MT7981B | 1 GB | Not yet |
| Cudy WR3000E v1 | MT7981B | 256 MB | Not yet |
| Cudy WR3000H v1 | MT7981B | 256 MB | Not yet |
| ASUS TUF-AX4200 | MT7986 | 512 MB | Not yet |
| ASUS RT-AX59U | MT7986 | 512 MB | Not yet |
| Banana Pi BPI-R3 | MT7986 | 2 GB | Not yet |
| Banana Pi BPI-R4 | MT7988 | 4 GB | Not yet |

The firmware of the maker is not supported, for example the one that GL.iNet ships. Install official OpenWrt.

Other targets with the same architecture may work, but nobody has tried. The same architecture alone is no proof: kernel modules and hardware offload differ.

The automatic tests install every package in a container with OpenWrt. A container has no real router network and no live tunnel, so the last column matters.
