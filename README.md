# VOID HvH Executor

Client-side Roblox Lua toolset intended for private HvH/PvP servers where client-side PvP tools are permitted.

## Loadstring

```lua
loadstring(game:HttpGet("https://raw.githubusercontent.com/robloxgameroblox228-code/-/main/void.lua?v=afeb130b"))()
```

## Controls

All features are controlled through the on-screen menu. There are no keyboard hotkeys. Drag the menu by its header.

- `WALKSPEED` slider — choose 16–300 in the menu.

## Features

- Target selection by screen-center FOV.
- Optional team and line-of-sight checks.
- Camera aim lock with smoothing.
- SpinBot with adjustable rotation speed.
- SpeedHack toggle with adjustable WalkSpeed and horizontal movement velocity (16–300).
- Noclip toggle that disables local character-part collisions and restores them on disable/unload.
- Auto Shoot while a target is selected.
- Adjustable FOV and unload button.

## Notes

The script is client-side. It does not create server-authoritative damage or bypass server checks. Auto Shoot uses the executor's click function when available, with Tool activation and VirtualInputManager fallbacks. Some games use custom weapon input/remotes, so firing support depends on the specific weapon implementation.
