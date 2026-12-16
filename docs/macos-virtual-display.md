# Virtual displays on macOS

## Conclusion

There is **no public API** for creating a display. MacDisplay uses `CGVirtualDisplay`, undocumented Objective-C classes
in CoreGraphics. It works on macOS 26.7.4 on Apple Silicon with SIP on, without administrator rights, a system extension
or an entitlement.

## What was checked

| Option | Result |
|---|---|
| Public CoreGraphics / ScreenCaptureKit headers | Nothing creates a display. ScreenCaptureKit only captures existing ones. |
| `CGVirtualDisplay`, `...Descriptor`, `...Mode`, `...Settings` | In the SDK's `CoreGraphics.tbd` as exported symbols, with no header. **Used.** |
| DriverKit / system extension | No DriverKit family for displays. Not possible. |
| Kernel extension with a virtual framebuffer | Needs reduced security on Apple Silicon. Rejected. |
| HDMI dummy plug | Works, but is hardware. |

The class shapes were read from the Objective-C runtime of the installed system (`class_copyPropertyList`,
`class_copyMethodList`), not guessed. The declarations are in `CVirtualDisplay.m`.

## How it behaves (tested)

- The display exists while the creating process holds the object. Quitting **or crashing** removes it, so a user can never
  be left with a stuck invisible screen (tested with `kill -9`).
- `applySettings:` can be called again to change resolution or refresh rate without recreating the display.
- **Trap:** a 2560x1440 display also offers scaled modes such as 1920x1080. When growing, macOS keeps the old resolution if
  it is still on the list. `VirtualDisplayManager` therefore selects the exact mode with `CGConfigureDisplayWithDisplayMode`.
- `hiDPI = 0` gives one pixel per point, so the receiver shows exactly the pixels macOS draws.
- macOS remembers the arrangement by vendor, product and serial number. These are constant, so a layout set in
  System Settings > Displays survives restarts.

## Keeping the MacBook as the main display

macOS places a new display to the right of the main one and keeps the main display. That is macOS's decision and could
change, so after creating the display `VirtualDisplayManager` checks: if the display is mirrored it is switched to
extended, and if it became the main display the previous one is restored. This happens only at creation. A later choice
in System Settings is respected.

## Implications

| | |
|---|---|
| App Store | Not possible: private API. |
| Notarization | Not blocked by private API use, but needs a paid Apple Developer certificate. Not done here. |
| Sandbox | Not used. Untested inside it. |
| SIP | No effect. |
| Permissions | None for the display. Capturing it needs Screen & System Audio Recording. |
| Intel Macs, macOS before 26 | Not tested. The app requires macOS 26. |
| Future macOS | May break. Classes are looked up at run time, so the app then reports an error instead of crashing. |

All of this sits behind `VirtualDisplayManager`; nothing else knows how the display is made.
