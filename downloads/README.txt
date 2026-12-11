VexelAssist download folder
===========================

Windows
-------
The 64 MB Windows build is hosted as a GitHub Release asset (kept out of Git
so the repository stays small):

  https://github.com/Usman16978/vexelbox/releases/latest/download/VexelAssist.exe

The download button on device-access.html points there directly. To publish a
new build, upload it to a GitHub Release with the asset name VexelAssist.exe
(any tag works; the "latest" URL always resolves to the newest release).

macOS / Linux
-------------
Build them from the source in:

  vexel-assist-helper/

and host the result the same way (GitHub Release) or place it in this folder.

Windows build from source:
  cd vexel-assist-helper
  build-windows.bat
  copy dist\VexelAssist.exe ..\jugadbox\downloads\VexelAssist.exe

If a platform URL is missing, the website shows a "Build from source" modal
instead of a broken download. Nothing installs automatically.

manifest.json accepts either a relative file name (served from this folder)
or an absolute URL (served from GitHub Releases / any CDN):

  {
    "windows": "https://github.com/Usman16978/vexelbox/releases/latest/download/VexelAssist.exe",
    "mac": "",
    "linux": ""
  }
