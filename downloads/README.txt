VexelAssist download folder
===========================

Place the built native helper binaries here so the Download buttons on
device-access.html work:

  VexelAssist.exe          (Windows x64)
  VexelAssist.dmg          (macOS Apple Silicon + Intel)
  VexelAssist.AppImage     (Linux x64)

Build them from the source in:

  vexel-assist-helper/

Windows:
  cd vexel-assist-helper
  build-windows.bat
  copy dist\VexelAssist.exe ..\jugadbox\downloads\VexelAssist.exe

macOS:
  ./build-macos.sh
  copy dist/VexelAssist-Mac.dmg to jugadbox/downloads/VexelAssist.dmg

Linux:
  ./build-linux.sh
  package dist/VexelAssist as an AppImage and copy it here as
  jugadbox/downloads/VexelAssist.AppImage

If a binary is missing, the website shows a "Build from source" modal instead
of a broken download. Nothing installs automatically.

After uploading a binary, set its filename in manifest.json, for example:

  {
    "windows": "VexelAssist.exe",
    "mac": "VexelAssist.dmg",
    "linux": "VexelAssist.AppImage"
  }
