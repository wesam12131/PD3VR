# PD3VR plugin source

Source code for the C++ plugin DLL used by the PD3VR profile. It runs inside UEVR and does
things the Lua scripts can't, such as activating, cancelling and restricting player abilities
and reading game properties. The Lua scripts talk to it through UEVR custom events.

## Building

Open `PD3VRFix.vcxproj` in Visual Studio (C++ desktop workload), pick `Release | x64` and build.

## Third-party code

| Folder | Project | Author | License |
|---|---|---|---|
| `uevr/` | [UEVR plugin headers](https://github.com/praydog/UEVR) | praydog | MIT |
| `safetyhook/safetyhook.*` | [SafetyHook](https://github.com/cursey/safetyhook) | cursey | Boost 1.0 |
| `safetyhook/Zydis.*` | [Zydis and Zycore](https://github.com/zyantific/zydis) | Florian Bernd, Joel Höner | MIT |

Full license texts are in `licenses/`.

## License

The mod's own code (`dllmain.cpp` and the project file) is MIT licensed, see `LICENSE`.
The third-party code in `uevr/` and `safetyhook/` stays under its own licenses listed above.
