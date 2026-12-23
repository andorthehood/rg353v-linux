# RG353V Linux

A barebones Debian ARM64 system for the Anbernic RG353V, using a patched mainline Linux 6.12 LTS kernel.

## Projects

| Project | Purpose | Status |
| --- | --- | --- |
| [portable](portable/README.md) | Boot Debian from the TF1 microSD card while retaining the Android installation in internal storage. | Hardware verified (V2 LCD) |
| [installer](installer/README.md) | Create a bootable SD installer that installs a fresh copy of the same Debian system into the RG353V's internal eMMC, replacing Android. | Internal boot requires hardware validation |

Both projects use the same Debian root filesystem, kernel, hardware drivers and display profiles. Each project has its own build and installation instructions.
