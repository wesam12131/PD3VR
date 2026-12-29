local tarray            = require "libs/core/tarray"
local plugin            = require "libs/core/plugin"
local uevr_lib          = require "libs/core/uevr_lib"
local Experimental      = {}
local uevrUtils         = require("libs/uevr_utils")
local animation         = require('libs/animation')
local controllers       = require('libs/controllers')
local attachments       = require("libs/attachments")
local hands             = require('libs/hands')
local ik                = require('libs/ik')
local gestures          = require('libs/gestures')
local Actions           = require("libs/Actions")
local mathLib           = require("libs/core/math_lib")
local handsAnimation    = require("libs/hands_animation")
local input             = require("libs/input")
local PD3UserConfig     = require("libs/config/PD3UserConfig")
local PD3AnimController = require("libs/PD3AnimationController")
local PD3Interactions   = require("PD3Interactions")
local PD3Inventory      = require("libs/PD3Inventory")

-- This module will present seperate hand models, Manual reloads, manual bolting, and so on


-- Crash Counter: ~224 -- what a milestone
--BSODS: 2
-- TODO:
-- SFX/Sound Manager to play sounds on manual reload, etc etc
--  need to simultaneously set and cache firing animation
-- Notes:
-- this uses a state system for hands,weapons,magazines and disables abilities like firing a weapon etc when not equipped
-- Disabling the gun abilities uses C++ code and parsing a Tarray table then editing its a few properties to something out of bounds
-- in the case of activating an ability, when it has already been de-activated
-- the C++ will momentarily restore its original properties to enable the ability, stores it aswell for reactivation later

-- Dominant hand is handled through attachments.registerOnGripUpdateCallback(function()
-- whilst the non dominant is handled through regular attachments functions
-- this was due to the fact that
-- the hand sometimes needed to be attached and not attach to, aswell as even if we got it running,
-- they couldn't attach to the same component, so big limitation.

-- for future multiplayer support:
--  Potential Solution 2: Use UE4SS and unused "RPC" or "ServerRPC" functions to send data from UEVR to UE4SS?


-- All created meshes MUST not be parented to the persistent level and deleted before a level restart/exit
-- to avoid a weird bug where the game starts tweaking out after a level restart

-- Disabling GA_Fire and invoking it myself could make for adaptive triggers but thats too much on the plate right now.

-- For support of new update introducing dualwield:
-- I've tried alot of things but  I think I finally figured it out
-- for determining which gun will fire first, SBZ uses the PlayerState.Primary/SecondaryEquippableAmmoLoaded.CurrentValue
-- If the current number is even, the right hand will fire, if it is uneven, the left hand will fire
-- the solid workflow should go like this:
-- you have to hook the  non dominant controller on press to trigger GA_FireDual....
-- store the OG value of the ammoloaded
-- Swap only the currentValue to either uneven or even number and don't go through functions to not update it for the player's ammo count ui
--  then when he fires, minus  from the ammoloaded and basically handle decreasing urself
-- boom, on-demand dual fire
-- When the player has a dualwield and a regular gun, GA_Fire will constantly be deleted and same for PlayerDualFire... ability
-- Currently un-needed, uncomment when support for it is present fully.
--[[           local defer1 = RegisterGASActivation("GA_Fire", "On", false, interceptRecoil,true)
        local defer2 = RegisterGASActivation("SBZPlayerFireDualWieldWeaponAbility", "On", false, interceptRecoil,true)
                local defer1 = RegisterGASActivation("GA_Fire", "On", false, interceptRecoil,true)
        RegisterGASActivation("GA_Equip_C", "After", false, function()
                    local CurrentEquippableIndex = pawn.CurrentEquippableIndex
                    if CurrentEquippableIndex == 0 and weaponsTable["Primary"].Name:find("Dual") then
                        defer2()
                    else
                        defer1()
                    end]]
--
-- For shotgun support:
-- To stop the player from chambering his weapon, we need to block GA_Playerendreloadcycle if autochamber is not present
-- it runs simultaneously with GA_Fire
-- seems to work well

DefaultVRState = {
    PrimaryHandIndex = PD3UserConfig.Settings["PreferredHand"],
    SecondaryHandIndex = Handed.Right == PD3UserConfig.Settings["PreferredHand"] and Handed.Left or Handed.Right,
    IsLeftHanded = Handed.Left == PD3UserConfig.Settings["PreferredHand"],
    IsMasked = false, -- PD3 one fires too early, mine is after equip animation
    IsCalibrating = false,
    BaseModel = nil,
    SuitModel = nil,
    HandModel = nil,
    HandStates = {
        RightHandState = {
            CurrentAction = "",
            CurrentItem = nil,
            IsAttached = false,
        },

        LeftHandState = {
            CurrentAction = "",
            CurrentItem = nil,
            IsAttached = false,
        },
    },
    HolsterSlots = {
        Secondary = nil, -- Secondary
        Pouch     = nil, -- Mags
        Phone     = nil,
        Throwable = nil
    }
}


local DefaultMagazineState        = {
    State = "",                      -- Gripped,Grabbed (difference is is it attached to the weapons or not),Dropped
    Model = nil,                     -- Can be magazine or bullet
    MaxMagazineCapacity = 0,
    LastMagazineGrabbedCapacity = 0, -- last recorded capacity after it is grabbed from the weapon
    LastGrabbedMag = 0,              -- to cooldown when grabbing it so it doesnt reinsert immediately, could substitute for intent checking if hand is going up
    IsMagazineGrabbable = true, -- self-explanatory
    UseBounds = false, -- Is it eligible for using mesh bounds for accurate interactions?
}

local defaultWeaponState          = {
    Model = nil,
    FakeModel = nil,          -- Used for any needed animations like moving a charging handle etc
    Family = nil,             -- AR, Pistol, etc
    Config = nil,             -- takes from WeaponFamiliesConfig
    ChargingHandleBone = nil, -- Needed for runtime modifications incase a weapon is modified/doesn't match its class  charging bone (ex: pump shotgun grip bone being the same as bolt)
    SecondaryGripBone = nil,
    Parts = {},               -- meshes attached to the gun (Magazine,scope,etc)
    BoltBones = {},           -- Any bones attached to the bolt, detected at runtime so we can drive them when gun is empty or bolt is manually moved
    Name = "",
    Slot = "",                -- Primary and secondary
    State = "",               -- Current State
    IsCyclePerRound = false,
    MagazineState = DefaultMagazineState

}
local defaultToolState            = {
    Model = nil,
    Config = nil, -- takes from ThrowableFamiliesConfig if throwable
    Actor = nil,
    Name = "",
    State = "",
}
local defaultInventorySlotState   = {
    isVisible = true,
    OriginalMesh = nil, -- Actual mesh for the holster to be derived off of
    Mesh = nil,         -- Replicated mesh
    IsRegisteredForGC = false
}
-- Non-runtime values, cycling bone and secondarygripbone can be overriden on a gun to gun basis in cacheEquippables
-- but most other guns do take their info from here
local WeaponFamiliesConfig        = {
    ["Weapon.Family.AssaultRifle"] = {
        CyclingBone         = { ["ChargingHandle"] = true },
        AutoEjectMag        = true,
        IsMagazineGrabbable = true,

        FallbackBone        = "ForeGrip"
    },
    ["Weapon.Family.Shotgun"] = {
        CyclingBone         = { ["ChargingHandle"] = true },
        AutoEjectMag        = false,
        IsMagazineGrabbable = false,

        --  FallbackBone        = "ForeGrip"
    },
    ["Weapon.Family.Marksman"] = {
        CyclingBone         = { ["ChargingHandle"] = true },
        IsMagazineGrabbable = true,
        AutoEjectMag        = true,

        FallbackBone        = "ForeGrip"
    },
    ["Weapon.Family.SMG"] = {
        CyclingBone         = { ["ChargingHandle"] = true },
        IsMagazineGrabbable = true,
        AutoEjectMag        = true,
        FallbackBone        = "VerticalGrip"
    },
    ["Weapon.Family.Sidearm.Pistol"] = {
        CyclingBone         = { ["ChargingHandle"] = true },
        IsMagazineGrabbable = false,
        AutoEjectMag        = true,
    },
    -- Each overkill weapon is under its own family
    ["Weapon.Family.Overkill.Saw"] = {
        CyclingBone         = {},
        IsMagazineGrabbable = true,
        AutoEjectMag        = false,
        FallbackBone        = "Grip"
        --Foregrip/grip,
    },
    ["Weapon.Family.Overkill.M606"] = {
        CyclingBone         = {},
        IsMagazineGrabbable = true,
        AutoEjectMag        = false,
        FallbackBone        = "Grip"
        --Foregrip/grip,
    },
    ["Weapon.Family.Overkill.Mamba"] = {
        CyclingBone         = {},
        IsMagazineGrabbable = false,
        AutoEjectMag        = false,
        FallbackBone        = "Grip"
        --Foregrip/grip,
    },
    ["Weapon.Family.Overkill.HET5"] = {
        CyclingBone         = {},
        IsMagazineGrabbable = true,
        AutoEjectMag        = false,
        FallbackBone        = "Grip"
        --Foregrip/grip,
    },
    ["Weapon.Family.Overkill.ARGES"] = {
        CyclingBone         = {},
        IsMagazineGrabbable = false,
        AutoEjectMag        = false,
        FallbackBone        = "Grip"
        --Foregrip/grip,
    },
}
local ThrowableFamiliesConfig     = {
    ["BP_ShockGrenade_C"] = {
        IsPin = true
    },
    ["BP_ThrowableKnife_C"] = {
        IsPin = false
    },
    ["BP_Throwable_FragGrenade_C"] = {
        IsPin = true
    },
    ["BP_Throwable_SmokeGrenade_C"] = {
        IsPin = true
    },
    ["BP_Throwable_Flashbang_C"] = {
        IsPin = true,
    },
    ["BP_Throwable_SpringGrenade_C"] = {
        IsPin = true,
    }
}
Experimental.Weapons              = {
    Current = nil,
    ["Primary"] = uevrUtils.deepCopyTable(defaultWeaponState),
    ["Secondary"] = uevrUtils.deepCopyTable(defaultWeaponState),
    ["Overkill"] = uevrUtils.deepCopyTable(defaultWeaponState)
}
Experimental.Tools                = {
    ["Throwable"] = uevrUtils.deepCopyTable(defaultToolState), -- Grenades,Knives, etc etc yada
    ["Tool"] = uevrUtils.deepCopyTable(defaultToolState)       -- ECM,bla bla shockwave etc
}

Experimental.VRState              = uevrUtils.deepCopyTable(DefaultVRState)

Experimental.VRState.HolsterSlots = {
    Secondary = uevrUtils.deepCopyTable(defaultInventorySlotState),
    Pouch     = uevrUtils.deepCopyTable(defaultInventorySlotState),
    Phone     = uevrUtils.deepCopyTable(defaultInventorySlotState),
    Throwable = uevrUtils.deepCopyTable(defaultInventorySlotState)
}

local weaponsTable                = Experimental.Weapons
local VRState                     = Experimental.VRState
local handStates                  = VRState.HandStates
local vr                          = uevr.params.vr

local PrimaryHandName             = PD3UserConfig.PreferredHandTypes[VRState.PrimaryHandIndex]
local SecondaryHandName           = PD3UserConfig.PreferredHandTypes[VRState.SecondaryHandIndex]
local PrimaryHandState            = handStates[PrimaryHandName .. "State"]
local SecondaryHandState          = handStates[SecondaryHandName .. "State"]
local currentMagazine             = {} -- Keep local just to not have to do if currentWeapon and currentWeapon.MagazineState everywhere

local isVRActivated               = false
local isSwiping                   = false
local inputEnabledOverride        = nil
local preservedAction



-- configurable
local swipeStrength                = 0.55
local punchStrength                = 0.9
local assistedPunch                = 0.60 -- Swipe/swing + punch lowers the threshold
local magGrabDistance              = 0.2
local magDisconnectionDistance     = 0.30
local grenadeDisconnectionDistance = 0.35
local offhandWeaponGrabDist        = 0.15

local lastButtonPress              = nil
local phoneState                   = nil
local Started                      = false




--OnEquipStateTimerDone?

function getCustomIKComponent(rigID)
    if PD3UserConfig.Settings["HandCoupling"] == "Experimental" and pawn and pawn.Mesh1P and pawn.Mesh1P.SkeletalMesh
        and pawn.Mesh1PGloves and pawn.Mesh1PGloves.SkeletalMesh
        and pawn.Mesh1PSuit and pawn.Mesh1PSuit.SkeletalMesh
        and pawn.Mesh1PBody and pawn.Mesh1PBody.SkeletalMesh then -- runs always so this ensure it doesnt on native
        return {
            { descriptor = "Pawn.Mesh1P" },
            { descriptor = "Pawn.Mesh1PGloves", animation = "Arms" },
            { descriptor = "Pawn.Mesh1PSuit" },
            { descriptor = "Pawn.Mesh1PBody" },
        }
    else
        return nil
    end
end

local function GetVREquippedWeapon()
    local isEquipped = weaponsTable.Current and weaponsTable.Current.Model
    if not isEquipped then
        InitializeStates()
        return nil
    end
    return isEquipped or nil
end
WeaponGripPresets = {
    ForeGrip = {
        rot = Experimental.VRState.SecondaryHandIndex == 0 and { 0, 57.5, 0 }
            or { 0, -32.5, -180 },
        boneA = "PalmSurface",
    },
    VerticalGrip = {
        rot = Experimental.VRState.SecondaryHandIndex == 0 and { 0, -77.5, 0 }
            or { 0, -32.5, -180 },
        boneA = SecondaryHandName,
        boneB = Experimental.VRState.SecondaryHandIndex == 0 and "LeftHandMiddle1" or "RightHandMiddle1",
        blend = 0.1
    }
}

-- populates Weapons.Primary and Weapons.Secondary
-- Getting messy cramming all of these in one table...
local function cacheEquippables()
    local weaponActors = uevrUtils.getAllActorsOfClass("Class /Script/Starbreeze.SBZRangedWeapon")

    for _, actor in ipairs(weaponActors) do
        if actor and actor.Mesh and actor.Owner == pawn and actor.EquippableIndex then
            local index = actor.EquippableIndex
            local equippableType = index == 0 and "Primary" or index == 1 and "Secondary" or "Overkill"
            local isModelValid = uevrUtils.validate_object(weaponsTable[equippableType].Model)

            if not isModelValid then
                -- OVK weapons need constant model swapping per each time a user drops and grabs it

                if equippableType == "Overkill" and not isModelValid and weaponsTable[equippableType] and weaponsTable[equippableType].Config then
                    weaponsTable[equippableType].Model = actor.Mesh
                end

                local equippableData = actor.EquippableConfig.EquippableData
                local equippableName = stripSuffix(equippableData.AccelByteReferenceName:to_string())
                local sbzEquippable = actor.Mesh:get_outer()
                local parts = sbzEquippable.ModularMeshComponent.VisibilityRig
                    and sbzEquippable.ModularMeshComponent.VisibilityRig.AttachChildren or {}
                local WeaponTable = weaponsTable[equippableType]
                local fakeModel = autoCreateMesh(actor.Mesh, { useDefaultPose = true, parent = pawn }, "PoseableMesh")
                local ModularMag, RegularMag

                WeaponTable.Family = equippableData.Family.TagName:to_string()
                WeaponTable.Config = WeaponFamiliesConfig[WeaponTable.Family] or nil --
                WeaponTable.IsCyclePerRound = equippableData.FireData.bIsReloadEndCycledEachRound
                WeaponTable.CycleMode = WeaponTable.IsCyclePerRound and "Pump" or ""

                WeaponTable.Name = equippableName
                WeaponTable.Slot = equippableType
                WeaponTable.Model = actor.Mesh
                WeaponTable.Equippable = sbzEquippable -- add this
                WeaponTable.FakeModel = fakeModel
                WeaponTable.Parts = parts


                QueueForGC(fakeModel)
                SetMeshVisibility({ fakeModel }, true)



                if not WeaponTable.Config then
                    uevrUtils.print(
                        "Weapon: " ..
                        equippableName ..
                        "(Class:" ..
                        WeaponTable.Family .. " )" .. "Doesnt have a  weapon config (Unsupported weapon type)",
                        LogLevel.Warning)
                    goto continue
                elseif WeaponTable.Config and not next(WeaponTable.Config.CyclingBone) then
                    uevrUtils.print("Weapon: " .. equippableName .. " Doesnt have a cycling bone", LogLevel.Info)
                end

                -- extract mags
                -- Some weapons have two mags or one,
                --the modular mag might interfere so I remove it from the parts+mag table


                for i, v in pairs(parts) do
                    local partName = v.SkeletalMesh:get_full_name()

                    if partName:find("Mag") then
                        if partName:find("SBZModular") then ModularMag = i else RegularMag = i end
                    end
                end
               if ModularMag and RegularMag then
                    table.remove(parts, ModularMag)
                     if ModularMag < RegularMag then RegularMag = RegularMag - 1 end
                    ModularMag = nil
                end
             

                --  VisualizeSocket(parts[ModularMag or RegularMag],"Body")
                --VisualizeSocket(parts[ModularMag or RegularMag],"Weapon")
                 --        VisualizeSocket(parts[RegularMag],"SpeedLoader")
                --  VisualizeSocket(parts[RegularMag],"Body")
                 --  VisualizeSocket(parts[RegularMag],"Weapon")
                -- extract bullets and bind their visibility to the mag's
                -- bullets only get created when the user reloads
                -- so I have to create them myself from the reference (that only took a few hours to figure out, very fun)
                -- these static meshes are highly fragile and will often silently error on normal methods so handle them carefully
                -- they also don't have physics so you have to attach a sphere/object with physics to them
                local ammoData = sbzEquippable.CurrentAmmoData
                local path = ammoData:get_fname_property("LoadedMesh"):to_string()
                local bullet = uevr.api:find_uobject("StaticMesh " .. path .. "." .. path:match("([^/]+)$"))
                table.insert(parts, bullet)

                -- Extract runtime values like maxMagazineCapacity,Cyclingmode
                -- Why is cycling mode a runtime value? Not all shotguns are pump and so on
                -- if its a mag then  we'll set it to the actual mag capacity, if its a bullet then force the max capacity to 1
                -- aswell as isbulletpercycle
                local maxMagazineCapacity = parts[ModularMag or RegularMag] and equippableData.FireData.AmmoLoadedMax or
                    1 -- total in loaded
                local CyclePerRound = equippableData.Family.TagName:to_string():find("Shotgun") and
                    maxMagazineCapacity == 1 and true or false
                local targetLocation, targetRotation = actor.Mesh:K2_GetComponentLocation(),
                    actor.Mesh:K2_GetComponentRotation()

                -- Populate magazine boolets?




                sbzEquippable.bIsEmpty = false
                WeaponTable.MagazineState.Model = parts[ModularMag or RegularMag] or
                    autoCreateMesh(bullet, { parent = pawn })
                                    WeaponTable.MagazineState.Model:SetVisibility(false, false)

                WeaponTable.ChargingHandleBone = next(WeaponTable.Config.CyclingBone) -- useless?
                WeaponTable.MagazineState.MaxMagazineCapacity = maxMagazineCapacity


                -- DynIK_LeftHand can vary on the fakemodel due to me setting UseDefault pose
                -- usedefaultpose is good cause I want to cancel out any gun state (weapon mid reload or empty can affect bolt)
                -- I could set temporary ammo but honestly I'd rather have this.
                if WeaponTable.CycleMode == "Pump" then
                    if actor.Mesh:DoesSocketExist(uevrUtils.fname_from_string("VerticalGrip")) then
                        WeaponTable.ChargingHandleBone = "VerticalGrip"
                    end
                elseif actor.Mesh:DoesSocketExist(uevrUtils.fname_from_string("ChargingHandle")) then
                    WeaponTable.ChargingHandleBone = actor.Mesh:DoesSocketExist(uevrUtils.fname_from_string(
                        "ChargingHandle")) and "ChargingHandle" or "Bolt"
                end

                local fname = uevrUtils.fname_from_string("DynIK_LeftHand")
                fakeModel:SetBoneTransformByName(fname, actor.Mesh:GetSocketTransform(fname, 2), 1)

                --- Detect if mags can be grabbed, I swear I don't want this shit BUT WHAT DO I DO ITS NOT LIKE SBZ GIVES A CLEAR LIST OF WEAPONPARTS
               -- hardcoding can kill itself, I'm not hardcoding jackshit
                local magMesh = parts[ModularMag or RegularMag]
                WeaponTable.MagazineState.IsMagazineGrabbable = WeaponTable.Config.IsMagazineGrabbable
                if not WeaponTable.MagazineState.IsMagazineGrabbable and magMesh and magMesh.GetSkeletalMeshAsset then
                    local gun = actor.Mesh:GetSkeletalMeshAsset():GetImportedBounds()
                    local mag = magMesh:GetSkeletalMeshAsset():GetImportedBounds()
                    WeaponTable.MagazineState.IsMagazineGrabbable = (mag.Origin.Z - mag.BoxExtent.Z) < (gun.Origin.Z - gun.BoxExtent.Z) - 2
                end
                 

                WeaponTable.MagazineState.UseBounds = magMesh and magMesh.GetSkeletalMeshAsset ~= nil
                -- Later, detect pistol mags standing out and change whether they can be gripped or not.
                -- Priority for bone placements: StatIK_LeftHand,DynIK_LeftHand,WeaponTags (overrides DynIK if StatIK is not found)
                local StatIKExists = actor.Mesh:DoesSocketExist(uevrUtils.fname_from_string("StatIK_LeftHand"))
                if  StatIKExists then
   WeaponTable.SecondaryGripBone = "StatIK_LeftHand"   -- runs for EVERY other tag

                else
               WeaponTable.SecondaryGripBone = "DynIK_LeftHand"  -- Set this incase WeaponTags doesn't find anything

          for i,v in pairs(plugin.getProperty(sbzEquippable, "WeaponTags")["GameplayTags"]) do
   
                     if v.TagName:find("VerticalGrip") then

                      --  WeaponTable.SecondaryGripPreset = WeaponGripPresets.VerticalGrip
                       -- WeaponTable.SecondaryGripBone = "VerticalGrip"
                        elseif    v.TagName:find("ForeGrip") then
                              WeaponTable.SecondaryGripPreset  = WeaponGripPresets.ForeGrip
                              WeaponTable.SecondaryGripBone  = "ForeGrip"

                      end
                    end
                end
                local wasTicking = actor.Mesh:IsComponentTickEnabled()
                -- I know this sounds janky as shit and unnecessary but honestly its for the better
                if equippableType ~= "Overkill" then
                    local oldTick = actor.Mesh.VisibilityBasedAnimTickOption
                    local ExclusionList = { "Charm", "L_", "Dyn", "bullet", "Barrel" }

                    local function runBoltScan()
                        local boltBones = {}
                        -- force the gun to animate and go empty so the bolt bones move
                        actor.Mesh:SetComponentTickEnabled(true)
                        actor.Mesh.VisibilityBasedAnimTickOption = 0
                        actor:SetActorTickEnabled(true)
                        local am = Actions:GetWeaponAmmo(equippableType, "Loaded")
                        Actions:SetWeaponAmmo(equippableType, "Loaded", 0)
                        sbzEquippable.bIsEmpty = true

                        uevrUtils.delay(50, function()
  

          
                                for _, bone in ipairs(animation.getBoneNames(actor.Mesh)) do
                                    local excluded = false
                                    for _, v in pairs(ExclusionList) do
                                        if bone:find(v) then excluded = true end
                                    end
                                    if not excluded then
                                        local OGPos = fakeModel:GetSocketTransform(uevrUtils.fname_from_string(bone), 2)
                                            .Translation
                                        local NewPos = actor.Mesh:GetSocketTransform(uevrUtils.fname_from_string(bone), 2)
                                            .Translation
                                        -- just compare against socket transform of fakemodel cause its static
                                        if kismet_math_library:VSize(kismet_math_library:Subtract_VectorVector(OGPos, NewPos)) > 0.01 then

                                            table.insert(boltBones, bone)
                                        end
                                    end
                                end

                            -- always put the gun back
                            sbzEquippable.bIsEmpty = false
                            Actions:SetWeaponAmmo(equippableType, "Loaded", am)
                            actor.Mesh.VisibilityBasedAnimTickOption = oldTick
                            actor.Mesh:SetComponentTickEnabled(wasTicking)


                            if WeaponTable.CycleMode == "Pump" and not uevrUtils.indexOf(boltBones, "Bolt") then
                                -- add bolt and the hand ik to move
                                table.insert(boltBones, "Bolt")
                                table.insert(boltBones, "DynIK_" .. HandedIndexToString(VRState.PrimaryHandIndex))
                            end
                            WeaponTable.BoltBones = boltBones
                        end)
                    end
                    -- don't scan while calibration is running
                    loopUntil("BoltScan" .. equippableType, 50, function()
                        if VRState.IsCalibrating then return end
                        runBoltScan()
                        return false
                    end)
                    -- Sometimes it is DYNIK, Sometimes it is an actual bone, this is weird
                    -- Should i bring back the parsing of weapon tags and override DynIK only then with the  removed presets
                end




                fakeModel:K2_AttachToComponent(actor.Mesh, "", 1, 1, 1, true)
                fakeModel:K2_SetWorldLocationAndRotation(targetLocation, targetRotation, false, reusable_hit_result,
                    false)

                BindMeshVisibilityToParent(actor.Mesh, { fakeModel })
                SetMeshVisibility({ actor.Mesh }, true)

                --VisualizeSocket(WeaponTable.Model,"ChargingHandle")
            end
        end
        ::continue::
    end

    -- Defer throwables until they're available, they're nil if the user doesn't have them
    local calibrationRequested = false
    loopUntil("DeferredThrowablesInit", 600, function()
        if not VRState.IsMasked then return end
        local throwableActor = pawn.ReplicatedThrowableArray and pawn.ReplicatedThrowableArray[1]
        local cachedthrowableExists = Experimental.Tools["Throwable"].Config

        if throwableActor then
            local class = throwableActor:get_class():get_fname():to_string()

            if ThrowableFamiliesConfig[class] then
                local throwable = Experimental.Tools["Throwable"]
                if not cachedthrowableExists then
                    throwable.Config = ThrowableFamiliesConfig[class]
                    throwable.Name = throwableActor:get_fname():to_string()
                    throwable.Model = throwableActor.StaticMesh
                    throwable.Actor = throwableActor
                    PD3Inventory.updateHolster("Throwable", throwable.Model, nil, true)
                end
                if not calibrationRequested then
                    if not PD3AnimController.FindinConfig(throwableActor:get_fname():to_string(), "GripPose") then
                        calibrationRequested = true
                        -- throwable.Lever = throwableActor.Lever or throwableActor.Mesh_Lever Unnecessary?
                        PD3AnimationController.AddToCalibrationQueue({
                            VRState.HandModel,
                            pawn.Mesh1PGloves,
                            "Throwable",
                            PrimaryHandName,
                            SecondaryHandName,
                            throwable.Name
                        })
                    else
                        calibrationRequested = true
                    end
                end
            end
        elseif cachedthrowableExists and not throwableActor then
            Experimental.Tools["Throwable"] = {}

            PD3Inventory.updateHolster("Throwable", nil, nil, false)
        end
    end)

    -- uevrUtils.updateDeferral("DeferredThrowablesInit")
    return true
end


function InitializeStates(weaponModel)
    if pawn and pawn.Mesh1P then
        local EquippableIndex = pawn.CurrentEquippableIndex
        local weaponModel = weaponModel or weaponsTable.Current and weaponsTable.Current.Model
        local equippableConfig = pawn.CurrentEquippableConfig
        local slot = EquippableIndex == 0 and "Primary" or EquippableIndex == 1 and "Secondary" or "Overkill"
        local weaponTable = weaponsTable[slot]
        local heisterName = pawn:get_fname():to_string():match("CH_(%a+)_")


        if not weaponsTable[slot].Model or not uevrUtils.validate_object(weaponsTable[slot].Model) then -- First initiation or last initiation failed
            -- Cache weapons, restrict abilities like firing etc and init animations
            local primaryWeapon, secondaryWeapon = weaponsTable["Primary"], weaponsTable["Secondary"]

            local isFinished                     = cacheEquippables()

            --  Only Restrict abilities when the mask is on to avoid a bug where weapons don't fire
            SetMeshVisibility({ primaryWeapon.Model, secondaryWeapon.Model }, false)
            PD3Inventory.Init(Experimental)
        end
        -- Bind meshes so that when SetMeshVisibility is called on the parent the children follow
        for weaponTable, v in pairs(weaponsTable) do
            if v.Model then BindMeshVisibilityToParent(v.Model, v.Parts) end
        end

        if not VRState.SuitModel then
            -- Create a poseable of the actual mesh so we can manipulate bone visibility
            -- and hide hands, I really tried to avoid this method but its just not possible as far as I know


            local SBZCustomizableSuitMeshes = pawn:K2_GetComponentsByClass(uevr.api:find_uobject(
                "Class /Script/Starbreeze.SBZCustomizableSuitMeshComponent"))

            for _, suit in pairs(SBZCustomizableSuitMeshes) do
                if suit:get_full_name():find("CharacterMesh0") then
                    VRState.SuitModel = autoCreateMesh(suit, { parent = pawn }, "PoseableMesh")
                    VRState.SuitModel:SetOnlyOwnerSee(false)
                    VRState.SuitModel:SetRenderInMainPass(true)
                    VRState.SuitModel:SetActive(true, false)

                    VRState.SuitModel:K2_AttachToComponent(VRState.BaseModel, "", 2, 2, 2, true)
                    VRState.SuitModel:K2_SetRelativeLocation(
                        uevrUtils.vector_3f(-12, 0, 0),
                        false, reusable_hit_result, false
                    )

                    QueueForGC(VRState.SuitModel)
                    SetMeshVisibility({ VRState.SuitModel }, PD3UserConfig.Settings["BodyVisibility"])
                    -- needs to be attached to both to work

                    local bonestoHide = { "Hand", "Arm", "ForeArm", "Elbow" } --"Neck"
                    -- hide hand bones incase the suit model has seperate hands
                    for _, boneName in ipairs(animation.getBoneNames(VRState.SuitModel)) do
                        for _, v in pairs(bonestoHide) do
                            if boneName:find(v) then
                                VRState.SuitModel:HideBoneByName(boneName, 0)
                            end
                        end
                    end


                    local isVisible, updated = PD3UserConfig.Settings["BodyVisibility"], PD3UserConfig.Settings
                        ["BodyVisibility"]
                    -- sync the suit's location to the VR basemodel so crouching syncs
                    RegisterEngineTick("Post", "SetSuitVisibility", function()
                        if VRState.BaseModel and uevrUtils.validate_object(pawn) and uevrUtils.validate_object(VRState.SuitModel) then
                            isVisible = PD3UserConfig.Settings["BodyVisibility"]
                            --print(updated,isVisible,"updated, isVisible")
                            if updated ~= isVisible then
                                SetMeshVisibility({ VRState.SuitModel }, isVisible)
                                updated = isVisible
                            end
                        end
                    end)
                end
            end
        end




        -- checked, runs all through init states
        if weaponModel then
            currentMagazine = weaponTable.MagazineState
            weaponsTable.Current = weaponsTable[slot]
            currentMagazine = weaponTable.MagazineState
            Actions:Equip(weaponsTable.Current, PrimaryHandState, VRState
                .PrimaryHandIndex,
                { Pose = "GripPose" })



            PD3Inventory.updateHolster("Pouch", currentMagazine.Model, "PoseableMesh", nil)
        end
    end
end

local function Init(meshComponentList)
    -- Extract needed IK models like base,body,glove
    for i, v in ipairs(meshComponentList) do
        for i = 0, v:GetNumMaterials() - 1 do
            v:ShowMaterialSection(i, 0, true, 0)
        end

        for _, boneName in pairs(animation.getBoneNames(v)) do
            v:UnHideBoneByName(uevrUtils.fname_from_string(boneName), 0)
        end
        if v.SkeletalMesh:get_full_name():find("Glove") then
            VRState.HandModel = v
        elseif v.SkeletalMesh:get_full_name():find("Suit") then
            -- This mesh contains the arms mostly, ithas only a lowerbody
            -- which is useless to me, can't even show the upper one
            -- Potentially could be in Glove or base
            -- need to later dynamically find out
            for i = 0, v:GetNumMaterials() - 1 do
                local mat = v:GetMaterial(i)
                local matName = mat and mat:get_fname():to_string():lower()
                if mat and matName then
                    local shouldMatShow = not matName:find("low", 1, true)
                    v:ShowMaterialSection(i, 0, shouldMatShow, 0)
                end
            end
            for i, v2 in pairs(animation.getBoneNames(v)) do
                local fname = uevrUtils.fname_from_string(v2)
                v:UnHideBoneByName(fname, 0)
            end
        elseif v.SkeletalMesh:get_full_name():find("Base") then
            VRState.BaseModel = v
        end
    end


    SetMeshVisibility({ pawn.Mesh1P, pawn.Mesh1PBody, pawn.Mesh1PGloves, pawn.Mesh1PSuit }, false)
    SetMeshVisibility(meshComponentList, true)

    InitializeStates()

    Actions:EnableRecoil(PD3UserConfig.Settings["Recoil"])

    -- local playerController = uevrUtils:get_player_controller()
    -- local mesh = ExperimentalModule.VRState.BaseModel
    --local RightGripBone = PD3UserConfig.PreferredHandTypes[1] .. "Weapon"
    --local LeftGripBone = PD3UserConfig.PreferredHandTypes[0] .. "Weapon"
    local animInstance = pawn.Mesh1P:GetAnimInstance()

    local lastMaskOnMontage
    VRState.IsMasked = pawn.SBZPlayerState.bIsMaskOn


    -- counteract special cases where these actions would momentarily break VR or degrade the experience

    -- Overkill weapon being equipped
    RegisterGASActivation("GA_Equip_C", "On", false, function()
        loopUntil("WaitForOVKMesh", 16, function()
            if pawn and uevrUtils.validate_object(pawn) then
                local CurrentEquippableIndex = pawn.CurrentEquippableIndex

                --   if weaponsTable["Overkill"].Model then

                --        weaponsTable["Overkill"].Model = nil
                --        weaponsTable["Overkill"].FakeModel:K2_DetachFromComponent()
                --       weaponsTable["Overkill"].FakeModel:K2_DestroyComponent()
                -- InitializeStates()
                --  PD3Inventory.updateHolster("")
                --  end

                if CurrentEquippableIndex == 2 then     -- Equipping an overkill weapon
                    if weaponsTable.Current and weaponsTable.Current.Model then
                        Actions:Unequip(PrimaryHandState, weaponsTable.Current, VRState
                            .PrimaryHandIndex)
                    end

                    InitializeStates(pawn.CurrentEquippable.Mesh)
                    if not PD3AnimController.FindinConfig(weaponsTable.Current.Name, "GripPose") then
                        PD3AnimationController.AddToCalibrationQueue({
                            VRState.HandModel,
                            pawn.Mesh1PGloves,
                            "Overkill",
                            PrimaryHandName,
                            SecondaryHandName,
                            weaponsTable.Current.Name
                        })
                    end
                    return false
                end
            end
        end)
    end)
    -- On down
    RegisterGASActivation("GA_Downed", "On", false, function()
        --   SetMeshVisibility({ pawn.CurrentEquippable.Mesh }, true)
        -- If a weapon is equipped, equip the secondary because that's what pd3 does
        if weaponsTable.Current and weaponsTable.Current.Slot == "Primary" then
            InitializeStates(weaponsTable.Current.Model)
        end
    end)

    -- aiming that is applied in secondaryhandweapongrip can be overriden so lets set it back
  local  lastTargetRestore = 0
RegisterGASActivation("GA_PlayerTarget_C", "After", false, function()
  loopUntil("AimForce",100,function() 
    if not uevrUtils.validate_object(pawn) then return false end
      local isActive =  pawn.bIsTargeting
      if not isActive then
    if SecondaryHandState.CurrentAction ~= "HoldingWeapon" then return false end
    if os.clock() - lastTargetRestore < 0.25 then return end
    
    lastTargetRestore = os.clock()
     pawn:Multicast_StartTargeting()
      else
        return false
         end
  end)

end)

    -- make shotgun path actually manual in VR
    RegisterGASActivation("GA_PlayerEndCycleReload_C", "On", false, function()
        if weaponsTable.Current and weaponsTable.Current.CycleMode == "Pump" then
            if not (PD3UserConfig.Settings["AutoChamber"] or PD3UserConfig.Settings["AutoReload"]) then
                RestrictAbilities(true, { "GA_PlayerEndCycleReload" })
            end
        end
    end)

    -- Manually drive the weapon's parts because most of them don't work or manual is a better option for them

    -- make shotgun path actually manual in VR

    local t = {
        ["Primary"] = Actions:GetWeaponAmmo("Primary", "Loaded"),
        ["Secondary"] = Actions:GetWeaponAmmo("Secondary", "Loaded")
    }
    RegisterGASActivation("GA_Fire", "Continuous", true, function()
        if weaponsTable.Current and weaponsTable.Current.Slot ~= "Overkill" then
            local currentAmmoCount = Actions:GetWeaponAmmo(weaponsTable.Current.Slot, "Loaded")
            if currentAmmoCount < t[weaponsTable.Current.Slot] then
                Actions:BoltWeapon(SecondaryHandState, weaponsTable.Current, VRState.HandModel,
                    VRState.SecondaryHandIndex,
                    "Auto", "", "Auto")
            end
            for i, v in pairs(t) do
                t[i] = Actions:GetWeaponAmmo(i, "Loaded")
            end
        end
    end)
    --  Only Restrict abilities when the mask is on to avoid a bug where weapons don't fire

    if not VRState.IsMasked then
        loopUntil("RestrictAfterEquip", 100, function()
            local montage = animInstance:GetCurrentActiveMontage()
            if montage then
                local name = montage:get_full_name()
                if name:find("Equip") and (name:find("Gun") or not name:find("Mask")) then
                    if not lastMaskOnMontage then lastMaskOnMontage = montage end
                end
            end
            if lastMaskOnMontage and not animInstance:Montage_IsPlaying(lastMaskOnMontage) then
                VRState.IsMasked = true
                PD3AnimController.Init(PrimaryHandName, SecondaryHandName, weaponsTable["Primary"].Name,
                    weaponsTable["Secondary"].Name)

                RestrictAbilities(true)
                return false
            end
        end)
    else     -- already masked on
        VRState.IsMasked = true
        RestrictAbilities(true)


        PD3AnimController.Init(PrimaryHandName, SecondaryHandName, weaponsTable["Primary"].Name,
            weaponsTable["Secondary"].Name)
    end
    -- On actiavtion, disable input, after disabling, disable override
    RegisterGASActivation("SBZPlayerViewTargetAbility", "On", false, function()
        inputEnabledOverride = true
    end)
    RegisterGASActivation("SBZPlayerViewTargetAbility", "After", false, function()
        inputEnabledOverride = nil
    end)
    RegisterGASActivation("GA_HumanShieldInstigator_C", "On", false, function()
        loopUntil("WaitForCarryActor", 200, function()
            if pawn.CurrentCarryActor then
                SetMeshVisibility({ pawn.CurrentCarryActor.Mesh }, true)
                return false
            end
        end)
    end)
end
function Experimental.ActivateExperimentalMode(pawn)
    -- Pass context to other scripts to avoid circular requiring
    local meshComponentList
    Started = true


    -- reset gesture holding states
    handsAnimation.setHoldingAttachment(VRState.PrimaryHandIndex, false)
    handsAnimation.setHoldingAttachment(VRState.SecondaryHandIndex, false)


    --we have a syncissue here
    -- This runs before Experimental.ActivateExperimentalMode because its a callback and getcustomIK above runs really early
    -- and even if we move getcustom IK here ik.lua will skip if it doesnt find getcustomIK
    -- the solution is to also defer this until



    ik.init(true)
end

-- DO NOT MOVE THESE TWO FUNCTIONS, ORDER MATTERS.
ik.registerOnMeshCreatedCallback(function(meshcomp)
    loopUntil("WaitForStart", 50, function()
        if Started and uevrUtils.validate_object(pawn) and uevrUtils.validate_object(pawn.CurrentEquippable) and uevrUtils.validate_object(pawn.CurrentEquippable.Mesh) and pawn.Mesh1P then
            Actions.Init(Experimental)

            gestures.Init(Experimental)
            PD3Interactions.init(Experimental)

            -- PD3UI.Init()
            Init(meshcomp)

            return false
        end
        return true
    end, true) -- do not destroy on return false, just deactivate
end)
attachments.registerOnGripUpdateCallback(function()
    if uevrUtils.validate_object(pawn) and pawn.Mesh1P then
        return PrimaryHandState.CurrentItem, VRState.BaseModel, PrimaryHandName .. "Weapon"
    end
end)

-- Gestures,Input, etc handling

-- Detection stuff should be here, execution should be in Actions.lua
-- special detection like punch/swipe
-- What a mess, need to make PD3Interactions fully take over after PD3Interactions proves its robustness

local function HandleWeaponEquip(WeaponSlot)
    if VRState.IsMasked then
        -- cancel if any previous
        local Slot = WeaponSlot == "Primary" and 0 or 1
        uevr.api:dispatch_custom_event("ActivateAbility",
            "GA_Equip" .. WeaponSlot .. "Weapon")
        local CachedMesh          = weaponsTable[WeaponSlot].Model
        local LastEquippableIndex = pawn.CurrentEquippableIndex

        uevrUtils.destroyDeferral("HasFinishedEquip")

        local CurrentSlot = weaponsTable.Current and
            (weaponsTable.Current.Slot == "Primary" and 0 or weaponsTable.Current.Slot == "Secondary" and 1) or 1
        if weaponsTable.Current and CurrentSlot ~= Slot then SetMeshVisibility({ pawn.CurrentEquippable.Mesh }, false) end

        loopUntil("HasFinishedEquip", 32, function()
            if (pawn.CurrentEquippableIndex ~= LastEquippableIndex or pawn.CurrentEquippableIndex == Slot) then
                -- Should replicate to other parts like scope/mags

                local customBinding

                -- Lua silently errors on [currentMagazine.Model] = true so that's that
                InitializeStates(weaponsTable[WeaponSlot].Model)
                SetMeshVisibility({ weaponsTable[WeaponSlot].Model }, true)
                customBinding = { [currentMagazine.State == ""] = currentMagazine.Model }
                SetMeshVisibility({ pawn.CurrentEquippable.Mesh, weaponsTable[WeaponSlot].Model }, true, customBinding)
                return false
            end
        end)
    end
end

-- Gesture handler, Different script? very much needed.
local function DetectMelee(hand, hasPunched, strength)
    if weaponsTable.Current and weaponsTable.Current.Model and PrimaryHandState.CurrentAction == "HoldingWeapon" then
        if (hand == VRState.PrimaryHandIndex or hasPunched) and strength then
            if (strength >= punchStrength and hasPunched) or strength >= assistedPunch and isSwiping then
                Actions:Melee()
                isSwiping = false
            end
        end
    end
end

local function detectSwipes(strength, hand)
    if strength >= swipeStrength and hand == VRState.PrimaryHandIndex then
        isSwiping = true
    elseif strength <= swipeStrength then
        isSwiping = false
    end
end





-- Un-needed,    incase it is though:
--  1 is open back, 0 is open forward,2 lcosed, 3 is prob lockpick -6 is uninteractable, 7 is breached forward, 8 is breached back
--[[  local isHeld = false
        for i,v in pairs(uevrUtils.find_all_of("Class /Script/Starbreeze.SBZInteractableDoor", false)) do
            if v and uevrUtils.validate_object(v) and  v.doorMesh or v.StaticDoorMesh or v.StaticFrameMesh  then

        PD3Interactions.AddNew(v:get_fname():to_string() .. "DoorInteraction", {
            Button = SecondaryHandName.."Shoulder",
            Handed = { [VRState.PrimaryHandIndex] = true },
            IsToggle = true,
            LazyLoaded = true,
            ActivationDistance = 2,
            Component =     v.doorMesh or v.StaticDoorMesh or v.StaticFrameMesh,
            OnGrab = function()
        --     local isGate
        print("hey")
        local isOpen =  (v.State ==  0  or   v.State  == 1 ) and true
    if isOpen then v:SetState(3) return end -- close

    local openSide  = v:IsOpenForwardFromLocation(uevrUtils.get_local_pawn().RootComponent:K2_GetComponentLocation()) and 0 or 1
    v:SetState(openSide)


    --     end)
            end,
            OnRelease = function()
            end,
            CanActivate = function()
                return true
            end
        })
        end
    end]]
-- swap the logic to use ongrab + on release  bruh
uevrUtils.delay(4000, function()
    -- HandleWeaponEquip("Primary")
end)
PD3Interactions.AddNew("GrabPrimary", {
    Gesture = gestures.Gesture.UNHOLSTER_BACKOFHEAD,
    Handed = { [VRState.PrimaryHandIndex] = true },
    OnGrab = function()
        --  print("equipping43")
        if weaponsTable.Current then
            if weaponsTable.Current.Slot == "Secondary" then
                PD3Inventory.updateHolster("Secondary", nil, "PoseableMesh",
                    true)
            end
            Actions:Unequip(PrimaryHandState, weaponsTable.Current,
                VRState.PrimaryHandIndex)
        else
            HandleWeaponEquip("Primary")
        end
    end,
    OnRelease = function()
        -- print("unequipping because!")
        --  Actions:Unequip(PrimaryHandState, weaponsTable.Current, VRState.HandModel, VRState.PrimaryHandIndex)
    end,
    CanActivate = function()
        if VRState.IsMasked and not VRState.IsCalibrating then return true else return false end
    end
})
PD3Interactions.AddNew("GrabSecondary", {
    Component = function() return VRState.HolsterSlots.Secondary.Mesh end,
    ActivationDistance = 0.2,
    CustomButtonTimeThreshold = 0.5,
    Button = PrimaryHandName .. "Shoulder",
    Handed = { [VRState.PrimaryHandIndex] = true },
    OnGrab = function()

        if weaponsTable.Current and weaponsTable.Current.Slot == "Secondary" then
            -- uneqeuip
            Actions:Unequip(PrimaryHandState, weaponsTable.Current, VRState.PrimaryHandIndex)
            PD3Inventory.updateHolster("Secondary", nil, "PoseableMesh", true)
        else
            HandleWeaponEquip("Secondary")
            PD3Inventory.updateHolster("Secondary", nil, "PoseableMesh", false)
        end
    end,
    OnRelease = function()
        if weaponsTable.Current then
            -- Actions:Unequip(PrimaryHandState, weaponsTable.Current, VRState.HandModel, VRState.PrimaryHandIndex)
        end
    end,
    CanActivate = function()
        if VRState.IsMasked and not VRState.IsCalibrating then return true else return false end
    end
})

PD3Interactions.AddNew("GrabPhone", {
    Component = function() return VRState.HolsterSlots.Phone.Mesh end,
    ActivationDistance = 0.1,
    Button = SecondaryHandName .. "Shoulder",
    CustomButtonTimeThreshold = 0.5,
    Handed = { [VRState.SecondaryHandIndex] = true },
    OnGrab = function()
        local phone = VRState.HolsterSlots.Phone.Mesh
        local secondaryHandPosition = VRState.BaseModel:GetSocketLocation(SecondaryHandName .. "Weapon", 0)
        -- Equip actual model for screen animations?
        --  SetMeshVisibility({ pawn.PrimaryTool.Mesh }, true)
        Actions:Equip(nil, SecondaryHandState,
            VRState.SecondaryHandIndex,
            { Pose = "GripPose", PropName = "Phone", Prop = phone, KeepRotation = true })
        SecondaryHandState.CurrentItem:K2_SetRelativeRotation(uevrUtils.rotator(0, 90, -20), false,
            reusable_hit_result, false)
        SecondaryHandState.CurrentAction = "HoldingPhone"
    end,
    OnRelease = function()
        if SecondaryHandState.CurrentAction == "HoldingPhone" then
            Actions:Unequip(SecondaryHandState, nil, VRState
                .SecondaryHandIndex, { CollisionEnabled = false, DestroyCurrentItem = true, Pose = "OriginalPose" })
            phoneState = nil
            lastButtonPress = nil
        end
    end,
    CanActivate = function()
        if SecondaryHandState.CurrentAction == "" and not VRState.IsCalibrating then
            return true
        end
    end

})

PD3Interactions.AddNew("MagEjectionKey", {

    Handed = { [VRState.PrimaryHandIndex] = true },
    Button = "X",
    -- IsToggle = true,
    OnGrab = function()
        if currentMagazine and PrimaryHandState.CurrentAction == "HoldingWeapon" and currentMagazine.State ~= "Dropped"
            and currentMagazine.State ~= "Gripped" and not PD3UserConfig.Settings["AutoReload"] then
            Actions:Reload(SecondaryHandState, VRState.HandModel, weaponsTable.Current, VRState.PrimaryHandIndex,
                "AutomaticEjection")
        end
    end,
    OnRelease = function()

    end,
    CanActivate = function()
        return true
    end
})
--
PD3Interactions.AddNew("ActivatePhone", {
    Button = "Y",
    Handed = { [VRState.SecondaryHandIndex] = true },

    OnGrab = function()
        if SecondaryHandState.CurrentAction == "HoldingPhone" then
            loopUntil("PhoneActivation", 100, function()
                if not lastButtonPress then lastButtonPress = os.clock() end
                local lastPressed = os.clock() - lastButtonPress
                if lastPressed >= 0.3 and lastPressed < 1 then
                    phoneState = "ActivateTool"
                elseif lastPressed >= 1 then
                    phoneState = "RequestOVKWeapon"
                end
            end)
        end
    end,
    OnRelease = function()
        uevrUtils.destroyDeferral("PhoneActivation")
        if phoneState then
            Actions:ActivatePhone(pawn, phoneState)
            phoneState = nil
        end
        lastButtonPress = nil
    end,
    CanActivate = function()
        if SecondaryHandState.CurrentAction == "HoldingPhone" then return true end
    end
})
PD3Interactions.AddNew("SecondaryHandWeaponGrip", {
    Button = SecondaryHandName .. "Shoulder",
    Handed = { [VRState.SecondaryHandIndex] = true },
    CustomButtonTimeThreshold = 0.5,
    ActivationDistance = 0.2,
    Component = function() return weaponsTable.Current and weaponsTable.Current.Model end,
    Bone = function() return weaponsTable.Current and weaponsTable.Current.SecondaryGripBone end,

    OnGrab = function()

            local HandleBone = weaponsTable.Current.ChargingHandleBone
            local weaponModel = weaponsTable.Current.Model
            local isLeftHanded = VRState.IsLeftHanded
            local SecondaryGripBone = weaponsTable.Current.SecondaryGripBone
            local SecondaryGripPreset = weaponsTable.Current.SecondaryGripPreset
            local ikCorrection
           -- If no modification to the weapon, use IK correction
           if not SecondaryGripPreset then
            ikCorrection = VRState.SecondaryHandIndex == 0 and uevrUtils.rotator(0, 77.5, 0) or
                uevrUtils.rotator(180, -77.5, 0)
            local zero, one = uevrUtils.vector(0, 0, 0), uevrUtils.vector(1, 1, 1)
            local inv = kismet_math_library:InvertTransform(kismet_math_library:MakeTransform(zero, ikCorrection, one))
            ikCorrection = kismet_math_library:TransformRotation(inv, uevrUtils.rotator(0, 0, 0))
   
           end

                  local preset = SecondaryGripPreset
            AttachHandAccurate(
                VRState.SecondaryHandIndex,
                VRState.BaseModel,
                weaponsTable.Current.FakeModel,
                SecondaryGripBone,
                preset and preset.rot or { ikCorrection.Pitch, ikCorrection.Yaw, ikCorrection.Roll },
                nil,
                SecondaryHandName,
                preset and preset.boneA,
                preset and preset.boneB,
                preset and preset.blend
            )
 
            SecondaryHandState.IsAttached = true
            SecondaryHandState.CurrentAction = "HoldingWeapon"
            pawn:Multicast_StartTargeting()

            --   handsAnimation.resetHandAnimations(VRState.SecondaryHandIndex)
            handsAnimation.setHoldingAttachment(VRState.SecondaryHandIndex, true)
            PD3AnimController.ApplyHandPose({
                TargetMesh = VRState.HandModel,
                AnimSlot = SecondaryHandName,
                Pose = "GripPose",
                PoseType = "Rotation",
                ObjectName = weaponsTable.Current.Name,
            })
    end,
    OnRelease = function()
        if SecondaryHandState.CurrentAction == "HoldingWeapon" or SecondaryHandState.CurrentAction == "HoldingBolt" then
              pawn:Multicast_StopTargeting()
            Actions:Unequip(SecondaryHandState, weaponsTable.Current, VRState.SecondaryHandIndex)
        end
    end,
    CanActivate = function()
        return weaponsTable.Current and weaponsTable.Current.Model and  SecondaryHandState.CurrentAction == ""
        --  end
    end
})


-- Grenades with a pin are two handed, primary grab only, pinless need a secondary hand only.
PD3Interactions.AddNew("PinThrowablePrimaryGrab", {
    Button = PrimaryHandName .. "Shoulder",
    Handed = { [VRState.PrimaryHandIndex] = true },
    CustomButtonTimeThreshold = 0.5,
    ActivationDistance = 0.15,
    Component = function() return VRState.HolsterSlots.Throwable and VRState.HolsterSlots.Throwable.Mesh end,
    --Bone =  function  ()  return weaponsTable.Current and weaponsTable.Current.SecondaryGripBone end,

    OnGrab = function()
        local throwable = Experimental.Tools["Throwable"]
        Actions:Equip(nil, PrimaryHandState,
            VRState.PrimaryHandIndex,
            { Prop = VRState.HolsterSlots.Throwable.Mesh, PropName = throwable.Name, Pose = "GripPose" })

        PrimaryHandState.CurrentAction = "HoldingThrowable"
    end,
    OnRelease = function()
        local throwable = Experimental.Tools["Throwable"]
        if SecondaryHandState.CurrentAction ~= "HoldingThrowable" and PrimaryHandState.CurrentAction == "HoldingThrowable" and throwable.State ~= "Active" then
            Actions:Unequip(PrimaryHandState, nil, VRState.PrimaryHandIndex)
        end
    end,


    CanActivate = function()
        if Experimental.Tools["Throwable"].Config and Experimental.Tools["Throwable"].Config.IsPin and VRState.HolsterSlots.Throwable.Mesh then
            if PrimaryHandState.CurrentAction == "" and not VRState.IsCalibrating and VRState.IsMasked then
                return true
            end
        end
    end
})
PD3Interactions.AddNew("ThrowablePinSecondaryGrab", {
    Button = SecondaryHandName .. "Shoulder",
    Handed = { [VRState.SecondaryHandIndex] = true },
    CustomButtonTimeThreshold = 0.5,
    ActivationDistance = 0.15,
    Component = function() return PrimaryHandState.CurrentItem end,
    --Bone =  function  ()  return weaponsTable.Current and weaponsTable.Current.SecondaryGripBone end,

    OnGrab = function()
        local throwable = Experimental.Tools["Throwable"]

        local primaryHandIndex = VRState.PrimaryHandIndex
        local secondaryHandIndex = VRState.SecondaryHandIndex
        AttachHandAccurate(
            secondaryHandIndex,
            VRState.BaseModel,
            PrimaryHandState.CurrentItem,
            "",
            VRState.SecondaryHandIndex == 0 and { 0, 12.5, 0 } or { 0, -12.5, 0 },
            nil,
            HandedIndexToString(secondaryHandIndex),
            "PalmSurface"
        )

        handsAnimation.resetHandAnimations(secondaryHandIndex)
        handsAnimation.setHoldingAttachment(secondaryHandIndex, true)
        PD3AnimController.ApplyHandPose({
            TargetMesh = VRState.HandModel,
            AnimSlot = SecondaryHandName,
            Pose = "GripPose",
            PoseType = "Rotation",
            ObjectName = throwable.Name
        }
        )

        SecondaryHandState.IsAttached = true
        SecondaryHandState.CurrentAction = "HoldingThrowable"
    end,
    OnRelease = function()
        local throwable = Experimental.Tools["Throwable"]
        if SecondaryHandState.CurrentAction == "HoldingThrowable" and throwable.State ~= "Active" then
            Actions:Unequip(SecondaryHandState, nil, VRState.SecondaryHandIndex)
        end
    end,


    CanActivate = function()
        local throwable = Experimental.Tools["Throwable"]
        if PrimaryHandState.CurrentAction == "HoldingThrowable" then
            if SecondaryHandState.CurrentAction ~= "HoldingThrowable" and throwable.State ~= "Active" then
                return true
            end
        end
    end
})
PD3Interactions.AddNew("ThrowablePinlessSecondaryHand", {
    Button = SecondaryHandName .. "Shoulder",
    Handed = { [VRState.SecondaryHandIndex] = true },
    CustomButtonTimeThreshold = 0.5,
    ActivationDistance = 0.15,
    Component = function() return VRState.HolsterSlots.Throwable and VRState.HolsterSlots.Throwable.Mesh end,
    --Bone =  function  ()  return weaponsTable.Current and weaponsTable.Current.SecondaryGripBone end,

    OnGrab = function()
        if Experimental.Tools["Throwable"].Config and VRState.HolsterSlots.Throwable.Mesh and VRState.IsMasked then
            local throwable = Experimental.Tools["Throwable"]
            local handtoEquipState = SecondaryHandState
            local handtoEquipName = SecondaryHandName
            local secondaryHandPosition = VRState.BaseModel:GetSocketLocation(SecondaryHandName .. "Weapon", 0)
            local handtoEquipPos = secondaryHandPosition
            local handtoEquipIndex = VRState.SecondaryHandIndex


            Actions:Equip(nil, handtoEquipState,
                handtoEquipIndex,
                { Prop = VRState.HolsterSlots.Throwable.Mesh, PropName = throwable.Name, Pose = "GripPose" })

            handtoEquipState.CurrentAction = "HoldingThrowable"
        end
    end,
    OnRelease = function()
        local throwable = Experimental.Tools["Throwable"]
        if throwable.Config and not throwable.Config.IsPin and SecondaryHandState.CurrentAction == "HoldingThrowable" then -- Not pressed and holding phone
            Actions:ActivateThrowable(Experimental.Tools["Throwable"], throwable.Actor)
            Actions:Unequip(SecondaryHandState, nil, VRState.SecondaryHandIndex,
                { DestroyCurrentItem = true, PropName = throwable.Name })
        end
    end,


    CanActivate = function()
        local throwable = Experimental.Tools["Throwable"]

        if throwable.Config and not throwable.Config.IsPin and SecondaryHandState.CurrentAction == ""
            and not VRState.IsCalibrating and VRState.IsMasked then
            return true
        end
    end
})
PD3Interactions.AddNew("GrabPouchItem", {
    Component = function() return VRState.HolsterSlots.Pouch.Mesh end,
    ActivationDistance = 0.2,
    CustomButtonTimeThreshold = 0.5,
    Button = SecondaryHandName .. "Shoulder",
    Handed = { [VRState.SecondaryHandIndex] = true },
    OnGrab = function()
        -- Equip a magazine/bullet from the pouch if any
        Actions:Equip(weaponsTable.Current, SecondaryHandState,
            VRState.SecondaryHandIndex,
            { Pose = "ReloadPose", Prop = currentMagazine.Model })
        SecondaryHandState.CurrentAction = "HoldingMag"
        currentMagazine.LastGrabbedMag = os.clock() -- don't let it auto-insert on the grab tick
    end,
    OnRelease = function()
        if SecondaryHandState.CurrentAction == "HoldingMag" then
            Actions:Unequip(SecondaryHandState, weaponsTable.Current, VRState.SecondaryHandIndex,
                { CollisionEnabled = true })
        end
    end,
    CanActivate = function()
        if IsButtonPressed(SecondaryHandName .. "Shoulder", 0.5) and weaponsTable.Current and weaponsTable.Current.Model and currentMagazine.Model then
            if not PD3UserConfig.Settings["AutoReload"] and SecondaryHandState.CurrentAction == ""
                and VRState.IsMasked and not VRState.IsCalibrating then
                return true
            end
        end
    end
})
PD3Interactions.AddNew("MagReinsertion", {
    Handed = { [VRState.SecondaryHandIndex] = true },

    ActivationDistance = function()
        return (weaponsTable.Current and weaponsTable.Current.CycleMode == "Pump") and 0.2 or 0.2
    end,
    Component = function() return weaponsTable.Current and weaponsTable.Current.Model end,
    Bone = function() return weaponsTable.Current and weaponsTable.Current.CycleMode == "Pump" and "Hinge" or "Mag" end,

    OnHover = function()
        loopUntil("MagReinsertionInProximity", 50, function()
            if not PD3UserConfig.Settings["AutoReload"] then
                if weaponsTable.Current and SecondaryHandState.CurrentAction == "HoldingMag" and SecondaryHandState.CurrentItem and
                    (currentMagazine.State == "Grabbed" or currentMagazine.State == "Dropped" or weaponsTable.Current.CycleMode == "Pump") then
                    -- Check distance of mag to the actual mag + check if it direction is somewhat matching
                    local magwellPos      = weaponsTable.Current.Model:GetSocketLocation(uevrUtils.fname_from_string("Mag"))
                    local PropMagPos      = SecondaryHandState.CurrentItem:K2_GetComponentLocation()

                    local PropMagUpVector = kismet_math_library:GetUpVector(SecondaryHandState.CurrentItem
                        :K2_GetComponentRotation())
                    local MagUpVector     = kismet_math_library:GetUpVector(currentMagazine.Model
                        :K2_GetComponentRotation())

                    local delta           = kismet_math_library:Dot_VectorVector(MagUpVector, PropMagUpVector)
                    if delta >= 0.5 then
                        if currentMagazine.LastGrabbedMag and os.clock() - currentMagazine.LastGrabbedMag >= 1
                            or weaponsTable.Current.CycleMode == "Pump" then
                            Actions:Reload(SecondaryHandState, VRState.HandModel, weaponsTable.Current,
                                VRState.SecondaryHandIndex,
                                "Manual")
                        end
                    end
                end
            end
        end)
    end,
    OnExitHover = function()
        uevrUtils.destroyDeferral("MagReinsertionInProximity")
    end,

    OnRelease = function()

    end,
    CanActivate = function()
        -- bwqewqeqweqw
        --  end
    end
})
-- I genuinely, whole heartedly hope whoever made an SMG have no "Mag" bone have a great and nice day in the SBZ offices
PD3Interactions.AddNew("MagGrip", {
    Button = SecondaryHandName .. "Shoulder",
    Handed = { [VRState.SecondaryHandIndex] = true },
    CustomButtonTimeThreshold = 0.5,
    ActivationDistance = 0.3,
    Component = function() return currentMagazine and (currentMagazine.UseBounds and currentMagazine.Model or weaponsTable.Current and weaponsTable.Current.Model) end,
    Bone = function() return currentMagazine and not currentMagazine.UseBounds and "Mag" or nil end,
    DistanceRelyOnBounds = function() return currentMagazine and currentMagazine.UseBounds end,
    RequireClearPath = function() return weaponsTable.Current and weaponsTable.Current.Model end,

    OnGrab = function()
        local MagPos = currentMagazine.Model:K2_GetComponentLocation()
        local secondaryHandPosition = VRState.BaseModel:GetSocketLocation(SecondaryHandName .. "Weapon", 0)
        if weaponsTable.Current and weaponsTable.Current.Model and SecondaryHandState.CurrentAction ~= "HoldingMag" and currentMagazine.State == "" 
         and  not  PD3UserConfig.Settings["AutoReload"] then
                    -- Mag bones are placed ontop of the actual mags
                    -- and I've tried but did not find mags that
                    -- have a bone at the middle of it
                    -- so I attach to the bone ontop of the mag
                    -- then I offset to its origin (middle I suppose)
                    -- Mag bone is not always guaranteed (rarely not) on certain guns like T32
                    -- The equalivent of it would be "Mag" on the actual weapon (-- why not just use the model's always?)
                    local magFname = uevrUtils.fname_from_string("Mag")
                    local existsOnMag = currentMagazine.Model:DoesSocketExist(magFname)
                    local SocketModel =  existsOnMag and  currentMagazine.Model or  weaponsTable.Current.Model
                    local socketTransform = SocketModel:GetSocketTransform(magFname, 0) 
 
                    local socketLoc =
                        SocketModel:GetSocketLocation(magFname)

                    local bounds =
                        currentMagazine.Model:GetSkeletalMeshAsset():GetImportedBounds()

                    local worldMiddle =
                        kismet_math_library:TransformLocation(
                            currentMagazine.Model:K2_GetComponentToWorld(),
                            bounds.Origin
                        )
                    local deltaLocal =
                        kismet_math_library:InverseTransformDirection(
                            socketTransform,
                            worldMiddle - socketLoc
                        )

                    local offset = {
                        0,
                        0,
                        deltaLocal.Z / 2
                    }

                    AttachHandAccurate(
                        VRState.SecondaryHandIndex,
                        VRState.BaseModel,
                        SocketModel,
                        "Mag",
                        VRState.SecondaryHandIndex == 0 and { 0, 12.5, 0 } or { 0, -12.5, 0 },
                        offset,
                        SecondaryHandName,
                        "PalmSurface"
                    )
                    handsAnimation.setHoldingAttachment(VRState.SecondaryHandIndex, true)

                    SecondaryHandState.IsAttached = true
                    SecondaryHandState.CurrentAction = "HoldingMag"
                    currentMagazine.LastGrabbedMag = os.clock()
                    currentMagazine.State = "Gripped"
                    handsAnimation.resetHandAnimations(VRState.SecondaryHandIndex)
                    handsAnimation.setHoldingAttachment(VRState.SecondaryHandIndex, true)
                    PD3AnimController.ApplyHandPose({
                        TargetMesh = VRState.HandModel,
                        PoseType = "Rotation",
                        AnimSlot = SecondaryHandName,
                        Pose = "ReloadPose",
                        ObjectName = weaponsTable.Current.Name
                    })
        end
    end,
    OnRelease = function()
        -- Handles grip cancelling and actual gun mag dropping
        if SecondaryHandState.CurrentAction == "HoldingMag"
            and currentMagazine.State == "Gripped"
            and not IsButtonPressed(SecondaryHandName .. "Shoulder") then
            Actions:Unequip(SecondaryHandState, weaponsTable.Current, VRState.SecondaryHandIndex)
            currentMagazine.LastGrabbedMag = 0
            currentMagazine.State = ""
        elseif currentMagazine.State == "Grabbed" then
            Actions:Unequip(SecondaryHandState, weaponsTable.Current, VRState.SecondaryHandIndex,
                { CollisionEnabled = true })
            currentMagazine.LastMagazineGrabbedCapacity = 0
            currentMagazine.State = "Dropped"
        end
    end,

    CanActivate = function()
        if SecondaryHandState.CurrentAction == "" and weaponsTable.Current and weaponsTable.Current.Model
        and weaponsTable.Current.MagazineState.IsMagazineGrabbable then
            return true
        end
    end
})
PD3Interactions.AddNew("RackWeapon", {
    Button = SecondaryHandName .. "Trigger",
    Handed = { [VRState.SecondaryHandIndex] = true },
    CustomButtonTimeThreshold = 0.5,
    ActivationDistance = 0.2,
    Component = function() return weaponsTable.Current and weaponsTable.Current.Model end,
    Bone = function() return weaponsTable.Current and weaponsTable.Current.ChargingHandleBone end,
    OnGrab = function()
        local RackingBone = weaponsTable.Current.ChargingHandleBone
        -- boltcatch is almost always on the opposite side of an AR
        --  for boltName, _ in pairs(weaponsTable.Current.Config.CyclingBone) do
        if weaponsTable.Current.CycleMode == "Pump" then
            preservedAction = "HoldingWeapon"
        else
            preservedAction = nil
        end

        Actions:BoltWeapon(SecondaryHandState, weaponsTable.Current, VRState.HandModel,
            VRState.SecondaryHandIndex,
            "Grab", RackingBone, "Manual")
 
    end,
    OnRelease = function()
        if SecondaryHandState.CurrentAction == "HoldingBolt" then
            SecondaryHandState.CurrentAction = preservedAction or SecondaryHandState.CurrentAction
            Actions:BoltWeapon(SecondaryHandState, weaponsTable.Current, VRState.HandModel,
                VRState.SecondaryHandIndex,
                "Drop", weaponsTable.Current.ChargingHandleBone)
            preservedAction = nil
        end
    end,


    CanActivate = function()
        if not (PD3UserConfig.Settings["AutoChamber"] or PD3UserConfig.Settings["AutoReload"]) and weaponsTable.Current and weaponsTable.Current.Model then
            if weaponsTable.Current and weaponsTable.Current.Model and not (PD3UserConfig.Settings["AutoChamber"] or PD3UserConfig.Settings["AutoReload"]) then
                local isPump = weaponsTable.Current.CycleMode == "Pump"
                return isPump and SecondaryHandState.CurrentAction == "HoldingWeapon" or
                    not isPump and SecondaryHandState.CurrentAction == "" -- pump: must already hold it
            end
        end
    end
})





-- TODO: port to PD3Interactions (90% done)
uevr.sdk.callbacks.on_xinput_get_state(function(retval, user_index, state)
    if PD3UserConfig.Settings["HandCoupling"] == "Experimental" and pawn and pawn.Mesh1P and VRState.BaseModel and uevrUtils.validate_object(VRState.BaseModel) then
        -- Equipping Primary/Secondary



        -- Hand is attached to the mag, awaiting disconnection
        if SecondaryHandState.CurrentAction == "HoldingMag" and currentMagazine.State == "Gripped" then
            local ControllerPos = controllers.getControllerLocation(VRState.SecondaryHandIndex)
            local MagPos = currentMagazine.Model:GetSocketLocation(
                uevrUtils.fname_from_string("Body"), 0)
            if not IsWithinRange(ControllerPos, MagPos, 0, magDisconnectionDistance) and weaponsTable.Current then
                currentMagazine.LastMagazineGrabbedCapacity = pawn.CurrentEquippable.AmmoLoaded
                Actions:Reload(SecondaryHandState, VRState.BaseModel, weaponsTable.Current,
                    VRState.SecondaryHandIndex, "Manual")
            end
        end

        -- Throwables
        -- Hand is attached to the throwable, awaiting disconnection
        local throwable = Experimental.Tools["Throwable"]
        if throwable and SecondaryHandState.CurrentAction == "HoldingThrowable" and throwable.Config and throwable.Config.IsPin and throwable.State ~= "Active" then
            local ControllerPos = controllers.getControllerLocation(VRState.SecondaryHandIndex)
            local ObjectPos = PrimaryHandState.CurrentItem:K2_GetComponentLocation()

            if not IsWithinRange(ControllerPos, ObjectPos, 0, grenadeDisconnectionDistance) then
                Actions:Unequip(
                    SecondaryHandState,
                    weaponsTable.Current,
                    VRState.SecondaryHandIndex,
                    {
                        PropName = throwable.Name
                    }
                )

                Actions:ActivateThrowable(throwable, throwable.Actor)
            end
        elseif throwable and throwable.State == "Active" and uevrUtils.isButtonNotPressed(state, GetButtonIndex(PrimaryHandName .. "Shoulder")) then
            throwable.State = "Thrown"
            Actions:ActivateThrowable(throwable, throwable.Actor)

            -- Primary owns the copied grenade mesh, destroy that visual copy
            Actions:Unequip(
                PrimaryHandState,
                nil,
                VRState.PrimaryHandIndex,
                {
                    CollisionEnabled = false,
                    DestroyCurrentItem = true,
                    PropName = throwable.Name,
                    Pose = "OriginalPose"
                }
            )
            throwable.State = ""
            handsAnimation.resetHandAnimations(VRState.PrimaryHandIndex)
            handsAnimation.setAutoHandleInput(true)
        end
    end
end)


gestures.registerSwipeDownCallback(detectSwipes, VRState.PrimaryHandIndex)
gestures.registerSwipeLeftCallback(detectSwipes, VRState.PrimaryHandIndex)
gestures.registerSwipeRightCallback(detectSwipes, VRState.PrimaryHandIndex)
gestures.registerPunchCallback(DetectMelee, VRState.PrimaryHandIndex)
--


local function cleanup()
    if weaponsTable.Current and uevrUtils.validate_object(weaponsTable.Current.Model) then
        -- pcall(Actions.Unequip, Actions, PrimaryHandState, weaponsTable.Current, VRState.PrimaryHandIndex)
    end

    if SecondaryHandState.CurrentItem and uevrUtils.validate_object(SecondaryHandState.CurrentItem) then
        -- pcall(Actions.Unequip, Actions, SecondaryHandState, SecondaryHandState.CurrentItem, VRState.SecondaryHandIndex)
    end


    ResetBindedMeshes() -- reset any  visibility binds between objects
    DestroyGCQueue()    -- destroy any created meshes so that we don't interrupt world loading/unloading
    PD3Inventory.Reset()

    -- Need to clear out all temporary info for heist restarting/joining
    for name, _ in pairs(weaponsTable) do
        if name ~= "Current" then
            weaponsTable[name] = uevrUtils.deepCopyTable(defaultWeaponState)
        else
            weaponsTable[name] = nil
        end
    end
    for name, _ in pairs(Experimental.Tools) do
        Experimental.Tools[name] = uevrUtils.deepCopyTable(defaultToolState)
    end

    for name, _ in pairs(VRState.HolsterSlots) do
        VRState.HolsterSlots[name] = uevrUtils.deepCopyTable(defaultInventorySlotState)
    end


    VRState.BaseModel, VRState.SuitModel, VRState.HandModel = nil, nil, nil
    VRState.IsMasked = false
    for _, s in pairs(VRState.HandStates) do
        s.CurrentAction, s.CurrentItem, s.IsAttached = "", nil, false
    end

    Started = false
    -- uevrUtils.updateDeferral("WaitForStart") -- Restart it
end
uevr.sdk.callbacks.on_script_reset(cleanup)

local FiredCountLevel = 0
uevrUtils.registerPreLevelChangeCallback(function(levelName)
    FiredCountLevel = FiredCountLevel + 1
    if FiredCountLevel > 1 then
        cleanup()
    end
end)
-- Force input states

uevrUtils.registerPostEngineTickCallback(function(_, delta)
    if inputEnabledOverride ~= nil then
        input.setDisabled(inputEnabledOverride)
        return
    end


    if vr.is_hmd_active() then
        if input.isDisabled() then
            input.setDisabled(false)
            vr.recenter_view()
    end
        elseif  not input.isDisabled() then
            input.setDisabled(true)
            isVRActivated = false
        end
end)

return Experimental
