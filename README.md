# PD3-UEVR-Profile
This profile utilizes UEVR's powerful injector to make Payday 3 VR support possible


[Features](https://github.com/wesam12131/PD3VR#features)

[Install Tutorial](https://github.com/wesam12131/PD3VR#tutorial)

[FAQ](https://github.com/wesam12131/PD3VR#faq)

[Controls](https://github.com/wesam12131/PD3VR#controls)

[Credits](https://github.com/wesam12131/PD3VR#credits)

(I'd like to point out the fact that this is very very WIP, I expect a ton of bugs and so should you. I do my best to add features and mitigate issues when I have enough free time so please be patient)

## Features
* Inverse Kinematics (IK)

* Full body visibility (optional)

* Weapon slot system 

* Throwables Support

* Animations support

* Two-handed weapon handling  

* Manual reloads, bolting, and magazine ejection

* Left-handed support

* Customizable aiming options, including HMD, right weapon, left weapon, and more
## Controls 

(Will get to adding an image hopefully soon)

Grabbing Objects: **Shoulder button**

Eject Mag: **X**

Rack Weapon: **Non-Dominant controller-trigger**

Activate Phone (Needs to be held): **Y** (Hold 2 seconds for OVK weapons and less for regular activation)


----------
## Legend for beginners:

Injector: Referring to PD3UEVRInjector (https://github.com/wesam12131/PD3VR-UEVR-Injector)

Profile:  referring to PAYDAY3-Win64-Shipping  (https://github.com/wesam12131/PD3VR/releases)

## Tutorial

1: Install and unzip  the [forked injector](https://github.com/wesam12131/PD3VR-UEVR-Injector)

2: Install the desired [profile version](https://github.com/wesam12131/PD3VR/releases) 

(ensure that the directory your installing in doesn't override the profile's name  to something like PAYDAY3-Win64-Shipping - Copy(1), if it happens, do rename it back to PAYDAY3-Win64-Shipping)

3: open the forked injector's exe, then press "import config" at the left-side menu and double click on the newly installed profile named PAYDAY3-Win64-Shipping

(If your on a non steam version of payday 3, rename the profile to the payday 3 executable name located in your PAYDAY3\Binaries\Win64)

4: Press Yes when it prompts you that it has DLLs. I plan to open source them aswell but they're mostly vibe-coded utility functions because lua can't do

5: Launch the game 
6:  Once your in the lobby, Go into settings and ensure you've turned the controller keybinds to Legacy, much better control for VR unless you want to make your own settings, Also turn off "Switch Weapon Automatically" and Hold to crouch.

7: Choose the payday 3 executable from the dropdown menu and press Inject

8: Wait a short bit, when your game freezes that means its injecting

9: after the game unfreezes. Look to your top-left and enable  *Show Advanced Options*

10: Scroll down and you'll see a "PAYDAY3 VR" tab pop up, configure your settings there

11: Once your ready, join a heist.

(If you don't see the PAYDAY3 VR tab, go into Lua Loader ---> Main --> Check the box of RigHandler.lua)
(If it says its calibrating, then don't interrupt it, so you dont end up with crooked animations)
(Close the menu by pressing  down on both joysticks and start playing)


## FAQ:
Q:The profile doesn't seem to be detected
A: Are you on an epic games/windows store version? If so, you may need to rename the profile to  (Xbox store/windows store: PAYDAY3-WinGDK-Shipping, Epic games: PAYDAY3Client-Win64-Shipping.exe)

Q: I am using Virtual desktop and it does not work
A: Enable Virtual Desktop Fix in UEVR's settings
Q: My camera disconnected from my body
a: Press RT+B

Q: My controllers don't work

A: Are you on a steam frame? My fork of joey's hodge wasn't updated up to that and I hope to do that when I get more time after I release 1.2.0

Q: How do I grab my primary?

A: grip the back of your head once

Q:My camera spins like crazy 

A: Enable righandler.lua or disable then renable it

Q: My camera/body doesn't follow where I'm heading

A: head to Lua loader --> PD3VR --> Change Movement orientation from the default (UEVR is default, in which it defaults to the game's) to something like HMD or controllers

Q: I encountered a bug, how do I report it?

A: I have a thread in FLAT2VR's server under #UE-Games, or DM me at @._wesam

# Credits:
(This project uses my modified fork of JoeyHodge's UEVR fork, which is based on Praydog's UEVR.)

(uses  a forked version of jbusfield's uevrlib, all props go out to them for their powerful library!)

Plugin DLL uses SafetyHook by cursey (Boost 1.0), Zydis by Florian Bernd and Joel Höner (MIT), and praydog's UEVR plugin headers (MIT). Source and licenses are in plugin-source/.

**(fan-made UEVR profile, not affiliated with Starbreeze/Overkill)**
