local uevrUtils      = require("libs/uevr_utils")
local controllers    = require("libs/controllers")
local input          = require("libs/input")
local handsAnimation = require("libs/hands_animation")

local SettingsModule = {

}

local ExperimentalModule
local SBZGameUserSettings = nil
function SettingsModule.getSBZUserSettings()
   SBZGameUserSettings =  SBZGameUserSettings and uevrUtils.validate_object(SBZGameUserSettings) 
   or uevrUtils.find_first_of("Class /Script/Starbreeze.SBZGameUserSettings",false)
  return  SBZGameUserSettings
end

local vr                                         = uevr.params.vr

local fileName                                   = "Payday3Config.json"
-- TODO:
--make those tables readonly
-- Transform to use configui.lua

SettingsModule.PreferredAimModeTypes             = {
  [input.AimMethod.UEVR] = "Game",
  [input.AimMethod.HEAD] = "Head/HMD",
  [input.AimMethod.RIGHT_CONTROLLER] = "Right Controller",
  [input.AimMethod.LEFT_CONTROLLER] = "Left Controller",
  [input.AimMethod.RIGHT_WEAPON] = "Weapon",
  --[input.AimMethod.LEFT_WEAPON] = "LeftWeapon",
}
SettingsModule.PreferredHandTypes                = {
  [1] = "RightHand",
  [0] = "LeftHand"
}
SettingsModule.PreferredMovementOrientationTypes = {
  [1] = "UEVR",
  [2] = "Head/HMD",
  [3] = "Right Controller",
  [4] = "Left Controller",
}

SettingsModule.HandCouplingTypes                 = {
  ["Native"]       = "Native",
  ["Experimental"] = "Experimental"
}
SettingsModule.Settings                          = {
  ["PreferredHand"] = 1,                -- 1 is right, 0 is left
  ["PreferredAimMode"] = 2,             -- Head
  ["PreferredMovementOrientation"] = 2, -- Head
  ["AutoReload"] = false,
  ["AutoChamber"] = false,
  ["BodyVisibility"] = true,
  ["HandCoupling"] = "Experimental",
  ["Recoil"] = true,
  
}

local calibrationText  = "Calibrate Slots"
local isCalibrating    = false
local SettingsChanges  = {}
local currentAimMode
SettingsModule.IsInitiated   = false

SettingsModule.Init  = function(experimental)
  SettingsModule.IsInitiated = true
  ExperimentalModule = require("PD3GameplayModes/Experimental")
  Actions =            require("libs/Actions")
setInterval(500,SeekChanges)

  uevr.lua.add_script_panel("Payday 3 VR", function()

    SettingsChanges["PreferredHand"] = table.pack(imgui.combo("Preferred Hand", SettingsModule.Settings["PreferredHand"],
      SettingsModule.PreferredHandTypes))

    SettingsChanges["PreferredAimMode"] = table.pack(imgui.combo("Preferred Aim Mode",
      SettingsModule.Settings["PreferredAimMode"], SettingsModule.PreferredAimModeTypes))

    SettingsChanges["PreferredMovementOrientation"] = table.pack(imgui.combo("Preferred Movement/Body Orientation",
    SettingsModule.Settings["PreferredMovementOrientation"], SettingsModule.PreferredMovementOrientationTypes))
      
    
    --SettingsChanges["PreferredBodyOrientation"] = table.pack(imgui.combo("Preferred Body Orientation",
  --  SettingsModule.Settings["PreferredBodyOrientation"], SettingsModule.PreferredMovementOrientationTypes))
      
    imgui.text_colored(
      "\n Native: Uses the actual player's hands. \n It locks both of your hands together but its comfy for those \n who don't feel like doing many actions such as: reloading,gripping,bolting,etc.\n \n Experimental: a fully independent semi IK rig that has free hands \n instead of both hands being locked to grip one weapon \n \n Experimental settings below:",
      0xFF0000FF)

    SettingsChanges["HandCoupling"] = table.pack(imgui.combo("Hand Coupling", SettingsModule.Settings["HandCoupling"],
      SettingsModule.HandCouplingTypes))
                imgui.text_colored(
      "(If experiencing low FPS and using OpenXR, try turning off motion smoothing (ASW), this may help a ton.) ",
      0xFF0000FF)
   
    SettingsChanges["AutoReload"] = table.pack(imgui.checkbox("Auto Reload", SettingsModule.Settings["AutoReload"]))
    SettingsChanges["AutoChamber"] = table.pack(imgui.checkbox("Auto Chamber", SettingsModule.Settings["AutoChamber"]))
    SettingsChanges["BodyVisibility"] = table.pack(imgui.checkbox("Body Visiblity",
      SettingsModule.Settings["BodyVisibility"]))
      SettingsChanges["Recoil"] = table.pack(imgui.checkbox("Recoil",SettingsModule.Settings["Recoil"]))

    local hasChanged
    for settingName, SettingValues in pairs(SettingsChanges) do
      hasChanged = SettingValues[1]
      if hasChanged then -- changed
        local newValue = SettingValues[2]

        SettingsModule.Settings[settingName] = newValue

        if settingName == "AutoChamber" and newValue then
          if ExperimentalModule.Weapons.Current and ExperimentalModule.Weapons.Current.Model then
            -- Reset last mag's capacity so it doesnt affect actual reloads later
            ExperimentalModule.Weapons.Current.MagazineState.LastMagazineGrabbedCapacity = 0
          end
        end

        if settingName == "AutoReload" then
          --update restrictabilities to include or disinclude GA_Reload
          RestrictAbilities(AreAbilitiesRestricted()) 
        end
        
             if settingName == "Recoil" then
          Actions:EnableRecoil(newValue)
        end

        SaveConfig() -- could defer this until the game is closed
      end
    end
  end)
end

function SettingsModule.OverrideSetting(settingName,value)
 SettingsModule.Settings[settingName] = value
  SeekChanges()
end



local isreticleDisabled
local SBZGameUserSettings
function SeekChanges()
  local lastAimMode = input.GetAimMethod()
  if not uevrUtils.getValid(SBZGameUserSettings) then SBZGameUserSettings = SettingsModule.getSBZUserSettings()   end
  
  local currentAimMode = SettingsModule.Settings["PreferredAimMode"]

  if currentAimMode ~= lastAimMode then
    if vr.is_hmd_active() then     -- Important, without this the user will crash
    if currentAimMode == 5 or currentAimMode == 6 then SettingsModule.Settings["PreferredAimMode"] = SettingsModule.Settings["PreferredHand"] == 1 and 5 or 6 end
                    --  Revert to HMD Aim when the player isn't holding a gun so interactions work

if (currentAimMode == 5 or currentAimMode == 6) and not ExperimentalModule.Weapons.Current then
    currentAimMode = SettingsModule.Settings["PreferredHand"] == 1 and 3 or 4
end
      input.setAimMethod(currentAimMode)
      lastAimMode = currentAimMode  
    end
  end

  -- reticle disabling
  -- swap to visible on HMD, UEVR aiming modes , and on native hand coupling mode
  local lastReticleState = currentAimMode == 1 or currentAimMode == 2 or SettingsModule.Settings["HandCoupling"] == "Native"
  if isreticleDisabled ~= lastReticleState and SBZGameUserSettings then
    SBZGameUserSettings.bUseReticle = lastReticleState
    isreticleDisabled = lastReticleState
  end


  -- Movement Orientation
  local currentorientationMode = SettingsModule.Settings["PreferredMovementOrientation"]

  -- uevr.params.vr.get_movement_orientation() works too
  local lastorientationMode = input.getMovementOrientationMethod()

  if currentorientationMode ~= lastorientationMode then
    if vr.is_hmd_active() then -- Important, without this the user will crash
      input.setMovementOrientationMethod(currentorientationMode)
        input.setPawnRotationMode(currentorientationMode)

      lastorientationMode = input.getMovementOrientationMethod()
    end
  end



  -- borientrotationtomovement+busecontorllerdesired rotation
  -- and body orientation is HMD+ right controller on the game
  -- Game body orientation set to ga
  if not vr.is_hmd_active() then -- Important, without this the user will crash
    -- Restore when the user exits VR to avoid crashing incase
    if input.getMovementOrientationMethod() ~= 0 then
     -- input.setMovementOrientationMethod(0)
    end
    if input.GetAimMethod() ~= 1 then
      --  vr.set_mod_value("VR_MovementOrientation", 0)
    end
  end
end

-- Consider using configui, saves and loads config files
function SaveConfig()
  json.dump_file(fileName, SettingsModule.Settings, 4)
end

function LoadConfig()
  if json.load_file(fileName) then
    SettingsModule.Settings = json.load_file(fileName)
  else
    SaveConfig()
    -- else just keep default settings
  end
end
LoadConfig()
return SettingsModule
