# PPSSPP FFmpeg archives

`PPSSPPFFmpeg.xcframework` contains the legacy libavcodec 57 ABI used by the
native PPSSPP core. Each slice combines avcodec, avdevice, avformat, avutil,
swresample and swscale into one static archive. Headers remain in
`../../cmake/ffmpeg/ios/universal/include` and are not exported as a module.

All four arm64 slices are compiled from the FFmpeg submodule pinned by PPSSPP
v1.20.4, commit `1e3b4965632f60b1d85360261d1b9dd45444bc71`, with its
`shared_options.sh` feature set. Each slice targets its own Apple SDK and a
minimum deployment target of 17.0.

Reproduction: run `Scripts/cores/build_ppsspp_ffmpeg.sh` from the repository.
It compiles outside the source tree and packages real platform slices; no Mach-O
platform rewriting is used. The matching upstream source and LGPL license are
in the FFmpeg submodule. See the core README for validation commands.
