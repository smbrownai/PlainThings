# Third-party notices

Plain Things' original code, documentation and project-owned assets are licensed under the MIT License in `LICENSE`. Third-party components retain their own licenses and copyright notices.

## Bundled fonts

- **JetBrains Mono Regular 2.304** — Copyright 2020 The JetBrains Mono Project Authors. Licensed under the SIL Open Font License 1.1. Source: https://github.com/JetBrains/JetBrainsMono/tree/v2.304
- **Source Code Pro Regular 2.042** — © 2023 Adobe, with Reserved Font Name “Source”. Licensed under the SIL Open Font License 1.1. Source: https://github.com/adobe-fonts/source-code-pro/tree/d3f1a5962cde503f9409c21e58527611d4a19ef1

Both fonts are distributed unmodified. Their complete notices and licenses are in `Sources/PlainThings/Resources/Fonts/OFL.txt` and `Sources/PlainThings/Resources/Fonts/SourceCodePro-OFL.txt` in the source tree. Mac builds include them in `Contents/Resources/Fonts/`; iPad builds include them in the app's resources. The fonts remain under the OFL and are not relicensed under MIT.

## System libraries and frameworks

Plain Things links the operating system's zlib through the local `CZlib` shim. zlib is by Jean-loup Gailly and Mark Adler and is available under the zlib license: https://www.zlib.net/zlib_license.html. No zlib implementation is vendored in this project.

Apple frameworks and SDKs, including system-provided libxml2, are linked through the platform SDK rather than copied into the source tree. Those components and Apple's development and distribution tools remain subject to their own terms; the project's MIT license does not relicense them.

## Inspiration

Plain Things draws inspiration from Notes, TextEdit, BBEdit, Heynote, and the many other text editors and buffers its creator has used over the years. These acknowledgements describe design inspiration, not a claim of affiliation or endorsement. Third-party product names belong to their respective owners.
