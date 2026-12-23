# 7-Zip 26.06 for macOS arm64

Copyright (C) 1999-2026 Igor Pavlov. Independent executable; Orzip source does not link against 7-Zip.

Official release: https://www.7-zip.org/download.html
Binary distribution: https://github.com/ip7z/7zip/releases/download/26.06/7z2606-mac.tar.xz
Source distribution: https://github.com/ip7z/7zip/releases/download/26.06/7z2606-src.tar.xz

SHA-256 before application signing:

- 7z2606-mac.tar.xz: b6f17920b4240940461dac8ef4009891881ac44d2a5ead625ede2ec8472185dd
- 7zz: 56cf8eb2fdc6f9c0ac5d7a3cd238505814ac8ed6b88a7c64a7e3256036252c60
- 7z2606-src.tar.xz: a4e374c8f864f51df48c2cfd0e1413ec3b2ea030deae852d6a655402ebb61ac4

The executable code is unmodified; packaging may apply a local macOS code signature. Complete corresponding source is included as 7z2606-src.tar.xz, with upstream License.txt, COPYING.txt and unRarLicense.txt. These files retain their original licenses and are not licensed under Orzip's Apache-2.0 license.

To rebuild or replace the helper, unpack the included source, follow its DOC/readme.txt and CPP/7zip/Bundles/Alone2 build instructions, and replace Contents/Resources/7zz in your local application copy; re-sign the local bundle after modifying it.
