The build uses Acode's iOS Alpine bridge, ios-linuxkit interpreter, libarchive
and ARM64 Alpine 3.21 minirootfs at revision
[c1b45acc](https://github.com/Acode-Foundation/Acode/tree/c1b45accfe5c639203fd131303509212e1a87b54/platforms/ios/Alpine).
Build on an Apple Silicon Mac with meson, ninja, llvm and lld installed through
Homebrew. The first build fetches the pinned source. Xcode caches subsequent builds.
TerminalAssets contains xterm.js and its fit addon with their MIT licenses.
