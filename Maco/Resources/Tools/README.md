# Bundled 7-Zip 26.06

Unmodified upstream arm64 and x86-64 executables, combined into a universal macOS executable with `lipo`. Maco signs embedded copies at build time. The main-app copy inherits its sandbox; the authenticated migration XPC service uses its own signed copy so local transfers preserve quarantine metadata without sandbox-added attributes. No executable is downloaded at app runtime.

Upstream: https://github.com/ip7z/7zip/releases/tag/26.06
Source: https://github.com/ip7z/7zip/releases/download/26.06/7z2606-src.tar.xz
License: `7zip-LICENSE.txt` (LGPL 2.1 or later, with the upstream notices and restrictions).

Upstream archives and SHA-256:

- https://github.com/ip7z/7zip/releases/download/26.06/7z2606-mac.tar.xz
  `b6f17920b4240940461dac8ef4009891881ac44d2a5ead625ede2ec8472185dd`
- https://github.com/ip7z/7zip/releases/download/26.06/7z2606-mac-x64.tar.xz
  `3af68b124052da7fc2a246c96b0bea6a68bfee389baa788f4cead1a133445586`

Universal executable SHA-256 before application signing: `b190ccc5220ac0f77fd739bde72639ef6dcd0a4644e56729d70b850a017aa74d`
