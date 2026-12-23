# RG353V Linux

A barebones Debian ARM64 system for the Anbernic RG353V, using a patched mainline Linux 6.12 LTS kernel.

## Projects

| Project | Purpose | Status |
| --- | --- | --- |
| [portable-minimal](portable-minimal/README.md) | Boot Debian from the TF1 microSD card while retaining the Android installation in internal storage. | Hardware verified (V2 LCD) |
| [installer-minimal](installer-minimal/README.md) | Boot a standalone SD installer and press START to install the same Debian system into internal eMMC, replacing Android. | Hardware verified (V2 LCD and internal eMMC) |

Both projects use the same Debian root filesystem, kernel, hardware drivers and display profiles. Each project has its own build and installation instructions.
