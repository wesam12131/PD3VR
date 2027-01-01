--local Actions = require "libs/Actions"
local ui_config          = require "libs/config/ui_config"
local widget             = require "libs/widget"
local PD3UI              = require "libs/PD3UI"
PD3AnimationController   = {}

local uevrUtils          = require("libs/uevr_utils")
local animation          = require('libs/animation')
local PD3Utility         = require("PD3Utility")
local handsAnimation     = require("libs/hands_animation")
-- Required later in init to avoid recursion
local Actions
local Experimental
local calibrationQueue
local isCalibrationPlaying
local calibWidget

-- Phone needs to be pre-included here !
local DefaultAnimTable   = {
    ["PrimaryHand"] = {
        CurrentObjectName = "", -- in the json file, this wraps all of the table, then in lua it is unpacked to DefaultAnimTable's form
        Animations = {
            ["GripPose"] = {},  -- Gun grip
            ["RackBoneGripPose"] = {},
            ["ReloadPose"] = {},
            ["FirePose"] = {},
            ["OriginalPose"] = {},
        },
        ActivePose = "",
        PoseType = "",
        CustomLocations = nil,
        IsPoseRecorded = false,
        IsActive = false -- ehh why do is active if activepose could be "" or OriginalPose

    },
    ["SecondaryHand"] = {
        CurrentObjectName = "",
        Animations = {
            ["GripPose"] = {},
            ["RackBoneGripPose"] = {},
            ["ReloadPose"] = {},
            ["FirePose"] = {},
            ["OriginalPose"] = {},
        },

        ActivePose = "",
        PoseType = "",
        CustomLocations = nil,
        IsPoseRecorded = false,
        IsActive = false -- ehh why do is active if activepose could be "" or OriginalPose
    },
    ["Weapon"] = {
        CurrentObjectName = "",
        Animations = {
            ["BoltAnimation"]          = {},
            ["ChargingHandleExtended"] = {} -- Positions,
        },
        ActivePose = "",
        PoseType = "",
        CustomLocations = nil,
        IsPoseRecorded = false,
        IsActive = false -- ehh why do is active if activepose could be "" or OriginalPose
    }

}
local defaultFingerNames = { "Index", "Thumb", "Pinky", "Middle", "Ring", "Flexor", "Extensor" }
local isdevMode          = false -- turn on to disable reading from a file, writing is unaffected but easily changeable
local AnimationsTable    = uevrUtils.deepCopyTable(DefaultAnimTable)

local pawn               = nil
local VRState            = nil
local hands              = { "PrimaryHand", "SecondaryHand" }
local configfileName     = "PD3AnimationInfo.json"

-- bro why animName and { animName} or hands why???
local cachedConfig
local function getConfig()
    if cachedConfig == nil then cachedConfig = json.load_file(configfileName) or {} end
    return cachedConfig
end

local function loadConfig(objectName, animName)
    local loadedConfig = getConfig()
    if loadedConfig and loadedConfig[objectName] then
        for _, anim in ipairs(animName and { animName } or hands) do
            for i, _ in pairs(AnimationsTable[anim].Animations) do
                if not loadedConfig[objectName][anim].Animations then loadedConfig[objectName][anim].Animations = {} end
                if not loadedConfig[objectName][anim].Animations[i] or loadedConfig[objectName][anim].Animations[i] == "Empty" then
                    loadedConfig[objectName][anim].Animations[i] = {}
                end
            end

            AnimationsTable[anim].Animations = uevrUtils.deepCopyTable(loadedConfig[objectName][anim].Animations)

            AnimationsTable[anim].CurrentObjectName = objectName
        end


        return true
    end
end
local function captureBoneDelta(srcMesh, bone, captureType)
    local boneFName = animation.findBoneFName(srcMesh, bone)
    if captureType == "Rotation" then
        local parentBoneName = animation.FindBoneParentFromCache(srcMesh, boneFName)
        local parentQuat = quatFromRotatorVec(srcMesh:GetSocketRotation(parentBoneName))
        local fingerQuat = quatFromRotatorVec(srcMesh:GetSocketRotation(boneFName))

        return boneFName, parentBoneName, quatMultiply(quatConjugate(parentQuat), fingerQuat)
    elseif captureType == "Location" then
        local location = srcMesh:GetSocketTransform(boneFName, 2).Translation
        return boneFName, nil, uevrUtils.vector_3f(location.X, location.Y, location.Z)
    end
end
--[[        for i, v in pairs(animation.GetFilteredBoneHierarchy(mesh, defaultFingerNames)) do
                            if v:find("Left") then
                                local _, parentBoneName, deltaQuat = captureBoneDelta(mesh, v, "Rotation")
                                local normalizedBoneName = stripSuffix(animation.findBoneFName(target, v):to_string()):gsub(
                                "^Right", ""):gsub("^Left", "")
                                local normalizedParentName = parentBoneName and
                                stripSuffix(parentBoneName):to_string():gsub("^Right", ""):gsub("^Left", "") or nil

                                table.insert(BonePoses, { normalizedBoneName, normalizedParentName, deltaQuat })
                            end
                        end]]
-- Pure distance calibraiton
-- Should I make the ability for MeshBone (one that is tracked, to be multiple so that we can)
-- We can then potentially store all of them, compare which was real closest and give it?

-- We want to know when SRCMesh's Lefthand gets too close to Target mesh's targetBone, then record Bonestuff and return it
-- RecordPoseOnClosestPoint(srcMesh,"LeftHand",Bonestuff,targetMesh,"ChargingHandle","Rotation",animInstance,function(finalRots)
--   PD3AnimationController.ApplyHandPose({ TargetMesh = target, AnimSlot = "SecondaryHand", Pose =
--      "RackBoneGripPose", ObjectName = ObjectName, RecordOnly = true, PreMappedBones = BoneRots })
--      onDone()

local function RecordPoseOnClosestPoint(mesh, meshBone, meshBonesToRecord, target, targetBone, PoseType, animInstance,
                                        RecordOnDistance, callback)
    local boneName = uevrUtils.fname_from_string(targetBone)
    local handPos = targetBone and target:GetSocketTransform(uevrUtils.fname_from_string("LeftHand"), 2).Translation or
        nil -- unimplemented
    local isStarted = false
    local isDone = false
    local isHand
    local _, closestDistance = nil, math.huge
    local BonePoses = {}


    RegisterEngineTick("Post", "RecordPoseOnClosestPoint", function()
        if isDone then return false end
        local montage = animInstance:GetCurrentActiveMontage()
        local isPlaying = montage ~= nil and montage:get_full_name():find("Inspect", 1, true) ~= nil
        local isAnimFinished = isStarted and not isPlaying
        isStarted = isStarted or isPlaying


        if isPlaying then
            local socketLoc = mesh:GetSocketTransform(boneName, 2).Translation

            local dx, dy, dz = socketLoc.X - handPos.X, socketLoc.Y - handPos.Y, socketLoc.Z - handPos.Z
            local distance = dx * dx + dy * dy + dz * dz
            if RecordOnDistance and distance <= RecordOnDistance or distance < closestDistance then
                closestDistance = distance
                BonePoses = {}
                for i, v in pairs(meshBonesToRecord) do
                    -- r we sure about nromalizing everything?
                    local _, parentBoneName, deltaQuat = captureBoneDelta(mesh, v, "Rotation")
                    local normalizedBoneName = stripSuffix(animation.findBoneFName(target, v):to_string()):gsub(
                        "^Right", ""):gsub("^Left", "")
                    local normalizedParentName = parentBoneName and
                        stripSuffix(parentBoneName):to_string():gsub("^Right", ""):gsub("^Left", "") or nil

                    table.insert(BonePoses, { normalizedBoneName, normalizedParentName, deltaQuat })
                end
            end
            -- uevrUtils.updateDeferral("CalibrateRackGrabAnim")
        elseif isAnimFinished or RecordOnDistance then
            isDone = true
            if callback then callback(BonePoses) end
            return false -- exit
            --   PD3AnimationController.ApplyHandPose({ TargetMesh = target, AnimSlot = "SecondaryHand", Pose =
            --  "RackBoneGripPose", ObjectName = ObjectName, RecordOnly = true, PreMappedBones = BoneRots })
            --onDone()
        end
    end)
end

local function doRackCalibration(onDone, Slot, targetMesh, srcMesh, ObjectName, animInstance)
    local slot = ExperimentalModule.Weapons[Slot]
    local RackBone = slot.ChargingHandleBone
    local gunMesh = slot.Model
    local handPos = targetMesh:GetSocketTransform(uevrUtils.fname_from_string("LeftHand"), 2).Translation
    local boneName = uevrUtils.fname_from_string(RackBone)
    local isStarted = false
    local isDone = false
    local _, closestDistance = nil, math.huge
    local BoneRots = {}
    uevr.api:dispatch_custom_event("ActivateAbility", "GA_EquippableInspect_C")


    RegisterEngineTick("Post", "CalibrateChargingHandle", function()
        if isDone or not uevrUtils.validate_object(animInstance) then return end
        local montage = animInstance:GetCurrentActiveMontage()
        local isPlaying = montage ~= nil and montage:get_full_name():find("Inspect", 1, true) ~= nil
        local isAnimFinished = isStarted and not isPlaying
        isStarted = isStarted or isPlaying


        if isPlaying then
            local socketLoc = gunMesh:GetSocketTransform(boneName, 2).Translation

            local dx, dy, dz = socketLoc.X - handPos.X, socketLoc.Y - handPos.Y, socketLoc.Z - handPos.Z
            local distance = dx * dx + dy * dy + dz * dz
            if distance < closestDistance then
                closestDistance = distance
                BoneRots = {}
                for i, v in pairs(animation.GetFilteredBoneHierarchy(srcMesh, defaultFingerNames)) do
                    if v:find("Left") then
                        local _, parentBoneName, deltaQuat = captureBoneDelta(srcMesh, v, "Rotation")
                        local normalizedBoneName = stripSuffix(animation.findBoneFName(targetMesh, v):to_string()):gsub(
                            "^Right", ""):gsub("^Left", "")
                        local normalizedParentName = parentBoneName and
                            stripSuffix(parentBoneName):to_string():gsub("^Right", ""):gsub("^Left", "") or nil

                        table.insert(BoneRots, { normalizedBoneName, normalizedParentName, deltaQuat })
                    end
                end
            end
            -- uevrUtils.updateDeferral("CalibrateRackGrabAnim")
        elseif isAnimFinished then
            print("animfinished")
            isDone = true
            print("closest:", closestDistance)
            if closestDistance <= 120 then
                PD3AnimationController.ApplyHandPose({
                    TargetMesh = targetMesh,
                    AnimSlot = "SecondaryHand",
                    Pose =
                    "RackBoneGripPose",
                    ObjectName = ObjectName,
                    RecordOnly = true,
                    PreMappedBones = BoneRots
                })
            end
            onDone()
            return false -- exit
        end
    end)
end
-- I do
-- I do not know how to take an animation from the actual gloves mesh so I just copy movement once after experiment activation and apply it, boom
-- should probably try to record gunfire rotations and apply it dynamically as your setting to not have the user wait 1 shot before the hands animate the trigger
--[[
                        The following function  does:
                        -- Checks if we have a previous config containing weaponName and under it would be animation data
                        -- If not, then:
                        -- Initiate an intial reload so we can record its rotations
                        -- check pawn.ReplicatedReloadState for Assault rifles cause pistols are handled differently
                        -- it gives off an approximate animation which I'm fine with instead of hand animating tons of weapons
                        (** could also check object bone positions to check when it gets close to hand/hand center bone etc**)
                        -- record it then and store it in the config, the config is seperate from the HandAnimation table
                        -- HandAnimation only takes the .Animation and other minor stuff from the Config
                        -- Config's layout is {"Pistol_SE5" = DefaultAnimTable }
                        ]]


function PD3AnimationController.calibrateAnimation(targetMesh, SourceMesh, Slot, PreferredHandName, SecondaryHandName,
                                                   ObjectName, callback)
    -- Speed up regular animations
    --[[    uevr.sdk.callbacks.on_pre_engine_tick(function()
                            local current = pawn.CurrentEquippableIndex
                            if current ~= lastEquippableIndex then
                                lastEquippableIndex = current
                                local montage = pawn:GetCurrentMontage()
                                if montage and (montage:get_full_name():find("Equip") or montage:get_full_name():find("Reload")) then
                                    montage:SetPlayRate(100.0)
                                end
                            end
                        end)]]


    if uevrUtils.getValid(pawn) then -- else retry
        local animInstance  = pawn.Mesh1P:GetAnimInstance()
        local isCheckActive = true


        -- calibrate holding animations for both hands for the
        local needsRackCalibration = (Slot == "Primary" or Slot == "Secondary") and
            not PD3AnimationController.FindinConfig(ObjectName, "RackBoneGripPose", "SecondaryHand")


        if Slot == "Secondary" then -- temp
            PD3AnimationController.ApplyHandPose({
                TargetMesh = targetMesh,
                SourceMesh = SourceMesh,
                AnimSlot =
                    PreferredHandName,
                Pose = "GripPose",
                PoseType = "Rotation",
                ObjectName = ObjectName,
                RecordOnly = true
            })
            PD3AnimationController.ApplyHandPose({
                TargetMesh = targetMesh,
                SourceMesh = SourceMesh,
                AnimSlot =
                    SecondaryHandName,
                Pose = "GripPose",
                PoseType = "Rotation",
                ObjectName = ObjectName,
                RecordOnly = true
            })

            local isfound = false
            local montage

            RegisterEngineTick("Post", "SecondaryReloadCalibration", function()
                if not pawn.CurrentEquippable then return end

                if animInstance then
                    montage = animInstance:GetCurrentActiveMontage()

                    if montage and montage.get_full_name and montage:get_full_name():find("Reload") and not isfound then
                        if animInstance:Montage_GetCurrentSection():to_string():find("Insert") then
                            PD3AnimationController.ApplyHandPose({
                                TargetMesh = targetMesh,
                                SourceMesh = SourceMesh,
                                AnimSlot =
                                    SecondaryHandName,
                                Pose = "ReloadPose",
                                PoseType = "Rotation",
                                ObjectName = ObjectName,
                                RecordOnly = true
                            })
                            -- uevr.api:dispatch_custom_event("CancelAbility", "GA_Reload")
                            callback()
                            isfound = true
                            return false -- exit
                        end
                    end
                end
            end)
        elseif Slot == "Primary" or Slot == "Overkill" then
            PD3AnimationController.ApplyHandPose({
                TargetMesh = targetMesh,
                SourceMesh = SourceMesh,
                AnimSlot =
                    PreferredHandName,
                Pose = "GripPose",
                ObjectName = ObjectName,
                PoseType = "Rotation",
                RecordOnly = true
            })
            PD3AnimationController.ApplyHandPose({
                TargetMesh = targetMesh,
                SourceMesh = SourceMesh,
                AnimSlot =
                    SecondaryHandName,
                Pose = "GripPose",
                ObjectName = ObjectName,
                PoseType = "Rotation",
                RecordOnly = true
            })


            local reloadArray = (pawn.ReplicatedReloadState and pawn.ReplicatedReloadState.Array and pawn.ReplicatedReloadState.Array.State) and
                pawn.ReplicatedReloadState.Array or nil
            local function trackReload()
                if isCheckActive then
                    -- if family is like an AR or non pistol/non revolver/ non shotgun
                    -- or animInstance:Montage_GetCurrentSection():to_string() == "Insert Ammo"
                    if reloadArray and (reloadArray.State == 2 or reloadArray.State == 3) or animInstance:Montage_GetCurrentSection():to_string() == "Insert Ammo" then
                        if targetMesh then -- RemoveMagazine
                            PD3AnimationController.ApplyHandPose({
                                TargetMesh = targetMesh,
                                SourceMesh = SourceMesh,
                                AnimSlot =
                                    SecondaryHandName,
                                Pose = "ReloadPose",
                                PoseType = "Rotation",
                                ObjectName = ObjectName,
                                RecordOnly = true
                            })
                            callback()
                            isCheckActive = false
                            return false
                        end
                    end
                else
                    return -- check isn't active
                end
            end

            if Slot ~= "Overkill" then RegisterEngineTick("Post", "PrimaryReloadCalibration", trackReload) else callback() end -- use post until you investigate on_pre_engine_tick
        elseif Slot == "Phone" then
            local isEquipped = false
            local phoneEquipMontage
            PD3AnimationController.ApplyHandPose({
                TargetMesh = targetMesh,
                SourceMesh = SourceMesh,
                AnimSlot =
                    SecondaryHandName,
                Pose = "OriginalPose",
                PoseType = "Rotation",
                ObjectName = ObjectName,
                RecordOnly = true
            })
            PD3AnimationController.ApplyHandPose({
                TargetMesh = targetMesh,
                SourceMesh = SourceMesh,
                AnimSlot =
                    PreferredHandName,
                Pose = "OriginalPose",
                PoseType = "Rotation",
                ObjectName = ObjectName,
                RecordOnly = true
            })

            loopUntil("CalibratePhoneMontage", 100, function()
                local montage = animInstance:GetCurrentActiveMontage()
                if phoneEquipMontage and not animInstance:Montage_IsPlaying(phoneEquipMontage) then
                    PD3AnimationController.ApplyHandPose({
                        TargetMesh = targetMesh,
                        SourceMesh = SourceMesh,
                        AnimSlot =
                            SecondaryHandName,
                        Pose = "GripPose",
                        PoseType = "Rotation",
                        ObjectName = ObjectName,
                        RecordOnly = true
                    })

                    callback()
                    return false
                end
                if montage then
                    local name = montage:get_full_name()
                    if name:find("Phone") and name:find("Unequip") and not phoneEquipMontage then
                        phoneEquipMontage =
                            montage
                    end
                end
            end)
            -- Open phone
            pawn.AbilitySystem:PressInputID(27)
            pawn.AbilitySystem:ReleaseInputID(27)
        elseif Slot == "PrimaryBolt" or Slot == "SecondaryBolt" then
            local wepTable       = Experimental.Weapons[Slot == "PrimaryBolt" and "Primary" or "Secondary"]
            local sbzEquippable  = wepTable.Equippable
            local actor          = wepTable.Model
            local slot           = wepTable.Slot
            local handleBoneName = uevrUtils.fname_from_string(next(wepTable.Config and wepTable.Config.CyclingBone or {}) or
                "ChargingHandle")
            local boltBoneName   = uevrUtils.fname_from_string("Bolt")

            local currentAmmo    = Actions:GetWeaponAmmo(slot, "Loaded")
            local hasHandle      = actor:DoesSocketExist(handleBoneName)
            local hasBolt        = actor:DoesSocketExist(boltBoneName)
            local handleRestPos  = hasHandle and actor:GetSocketTransform(handleBoneName, 2).Translation or
                uevrUtils.vector_3f(0, 0, 0)
            local boltRestPos    = hasBolt and actor:GetSocketTransform(boltBoneName, 2).Translation or
                uevrUtils.vector_3f(0, 0, 0)


            Actions:SetWeaponAmmo(slot, "Loaded", 0)
            sbzEquippable.bIsEmpty = true

            uevrUtils.delay(1000, function()
                local handleTravel  = hasHandle and
                    actor:GetSocketTransform(handleBoneName, 2).Translation.X - handleRestPos.X or 0
                local boltTravel    = hasBolt and actor:GetSocketTransform(boltBoneName, 2).Translation.X - boltRestPos
                    .X or 0
                local forwardTravel = nil

                if math.abs(handleTravel) > 0.01 then                -- pistol: charging handle moved, so take it (Accurate as far as I care)
                    forwardTravel = handleTravel
                elseif hasBolt and math.abs(boltTravel) > 0.01 then  -- AR: charging handle doesnt move so base it off the bolt's (Accurate as far as I care)
                    forwardTravel = boltTravel
                elseif hasBolt and wepTable.CycleMode == "Pump" then -- pump, charging handle to  bolt (Accurate as far as I care)
                    local gap = boltRestPos.X - handleRestPos.X
                    if math.abs(gap) > 0.01 then forwardTravel = gap end
                elseif not hasBolt then
                    -- No bolt means no accurate of estimation, here's the shitty automation part I wanted, I'm setting some meshes's bolt maxtravels manually if they over shoot
                    -- just set to length for automation, good enough.
                    forwardTravel = -handleRestPos.X

                    -- Need branch for revolvers, they have a bolt bone, and don't meet any of these
                end
                if not forwardTravel then forwardTravel = hasBolt and (boltRestPos.X - handleRestPos.X) or 0 end

                if forwardTravel then
                    wepTable.MaxBoltTravel = uevrUtils.vector_3f(handleRestPos.X + forwardTravel, handleRestPos.Y,
                        handleRestPos.Z)
                    wepTable.BoltTravelX = forwardTravel
                    PD3AnimationController.SaveCalibratedPose("Weapon", "ChargingHandleExtended", wepTable.Name,
                        { ["ChargingHandle"] = forwardTravel })
                end

                sbzEquippable.bIsEmpty = false
                if pawn.ReplicatedReloadState and pawn.ReplicatedReloadState.Array then
                    pawn.ReplicatedReloadState.Array.bIsEmptyCycleNeeded = false
                end

                Actions:SetWeaponAmmo(slot, "Loaded", currentAmmo)
                callback()
            end)
        elseif Slot == "Throwable" then
            local throwableEquipMontage
            loopUntil("CalibrateThrowMontage", 100, function()
                local montage = animInstance:GetCurrentActiveMontage()


                if throwableEquipMontage and not animInstance:Montage_IsPlaying(throwableEquipMontage) then
                    PD3AnimationController.ApplyHandPose({
                        TargetMesh = targetMesh,
                        SourceMesh = SourceMesh,
                        AnimSlot =
                            SecondaryHandName,
                        Pose = "GripPose",
                        PoseType = "Rotation",
                        ObjectName = ObjectName,
                        RecordOnly = true
                    })

                    uevr.api:dispatch_custom_event("CancelAbility", "GA_ThrowItem_C")
                    -- Replicate to other hand
                    AnimationsTable["PrimaryHand"].Animations["GripPose"] =
                        AnimationsTable["SecondaryHand"].Animations["GripPose"]
                    PD3AnimationController.SaveCalibratedPose(
                        "PrimaryHand",
                        "GripPose",
                        ObjectName,
                        AnimationsTable["PrimaryHand"].Animations["GripPose"]
                    )
                    PD3AnimationController.SaveCalibratedPose(
                        "PrimaryHand", "OriginalPose", ObjectName,
                        AnimationsTable["PrimaryHand"].Animations["OriginalPose"]
                    )

                    PD3AnimationController.SaveCalibratedPose(
                        "SecondaryHand", "OriginalPose", ObjectName,
                        AnimationsTable["SecondaryHand"].Animations["OriginalPose"]
                    )
                    callback()
                    return false
                end
                if montage then
                    local name = montage:get_full_name()
                    -- ThrowingKnifeEquip for throwing knives
                    -- Spherical_Std_Equip_ for grenades
                    -- CylinderS_Std_Equip for flashbangs
                    -- Cylinder_Std_Equip for shockwave
                    if (name:find("Spherical") or name:find("Cylinder") or name:find("ThrowingKnife")) and name:find("Equip") and not throwableEquipMontage then
                        throwableEquipMontage = montage
                    end
                end
            end)
            uevr.api:dispatch_custom_event("ActivateAbility", "GA_ThrowItem_C")
        end


        -- If we are calibrating weapons, initiate their reloads so functions above can catch the animation

        -- if needsRackCalibration then
        --doRackCalibration(function()
        -- if Slot == "Secondary" or Slot == "Primary" then
        --      print("it is done, dispatching ga reload")
        --           uevrUtils.delay(2000,function()
        --           uevr.api:dispatch_custom_event("ActivateAbility", "GA_Reload_C")
        --           end)

        --   end
        --  end, Slot, targetMesh, SourceMesh, ObjectName, animInstance)
        if Slot == "Primary" or Slot == "Secondary" then
            uevr.api:dispatch_custom_event("ActivateAbility", "GA_Reload_C")
        end
    end
end

local function RegisterAnimatorTick()
    --match the tick IK/animation.lua uses, don't desync it otherwise hands would be wobbling
    RegisterEngineTick("Post", "Animator", function(_, dt)
        if uevrUtils.getValid(pawn) and uevrUtils.getValid(pawn.Mesh1P) and VRState then
            for name, animTable in pairs(AnimationsTable) do
                -- Swap them out incase primary hand is left hand


                if animTable.IsActive and animTable.Mesh and uevrUtils.validate_object(animTable.Mesh) then
                    local time = animTable.ActivePose == "OriginalPose" and 1 or
                        math.min((os.clock() - animTable.StartTime) / 0.3, 1)
                    for indx, data in ipairs(animTable.Animations[animTable.ActivePose]) do
                        local NewBoneName = data[1]
                        local targetMesh = animTable.Mesh
                        local side
                        if name == "PrimaryHand" then
                            side = VRState.PrimaryHandIndex == 1 and "Right" or "Left"
                        else
                            side = VRState.PrimaryHandIndex == 1 and "Left" or "Right"
                        end


                        if animTable.PoseType == "Rotation" then
                            local parentBoneName, deltaQuat = data[2], data[3]
                            local resolvedBoneName = side .. NewBoneName
                            local resolvedParentName = side .. parentBoneName

                            local parentRotNow = targetMesh:GetBoneRotationByName(
                                animation.findBoneFName(targetMesh, resolvedParentName), 0)
                            local parentQuatNow = quatFromRotatorVec(parentRotNow)

                            if not animTable.RecordOnly then -- make each one just set once instead of every interval?
                                -- Lerp it for better animations?
                                local boneName = animation.findBoneFName(targetMesh, resolvedBoneName)

                                -- Inhand bone  on thumb or other bones seems to highly offset the hand when applying OriginalPose so we can't modify it.

                                -- targetMesh:ResetBoneTransformByName(animation.findBoneFName(targetMesh, side .. NewBoneName)) -- sure it might deviate a few degrees but this resets it
                                if not (animTable.ActivePose == "OriginalPose" and NewBoneName:find("InHand")) then
                                    local startLocal = animTable.StartRots[boneName]
                                    if not startLocal then
                                        startLocal = quatMultiply(quatConjugate(parentQuatNow),
                                            quatFromRotatorVec(targetMesh:GetBoneRotationByName(boneName, 0)))
                                        animTable.StartRots[boneName] = startLocal
                                    end
                                    local blendedLocal = quatNlerp(startLocal, deltaQuat, time)
                                    targetMesh:SetBoneRotationByName(boneName,
                                        quatToRotatorVec(quatMultiply(parentQuatNow, blendedLocal)), 0)
                                end
                            end

                        elseif animTable.PoseType == "Location" then
                            if not animTable.RecordOnly then
                                local loc = data[3]
                                targetMesh:SetBoneLocationByName(
                                    animation.findBoneFName(targetMesh, NewBoneName),
                                    uevrUtils.vector_3f(loc.X, loc.Y, loc.Z),
                                    0
                                )
                            end
                        end
                                                    -- Stop the animation
                            if indx == #animTable.Animations[animTable.ActivePose] then
                                if animTable.RecordOnly or animTable.ActivePose == "OriginalPose" then
                                    animTable.IsActive = false
                                    animTable.ActivePose = ""
                                elseif time >= 1 then
                                    animTable.IsActive = false
                                end
                            end
                    end
                else
                end
            end
        end
    end, 0)
end

-- Dominant hand, Secondary hand, Primary weapon name, secondary weapon name, throwable
function PD3AnimationController.Init(PreferredHandName, SecondaryHandName, PrimaryName, SecondaryName)
    calibrationQueue = {}
    isCalibrationPlaying = false
    calibWidget = nil
    Actions = Actions or require("libs/Actions")
    Experimental = Experimental or require("PD3GameplayModes/Experimental")
    VRState = Experimental.VRState
    pawn = uevrUtils.get_local_pawn()
    local HandModel = VRState.HandModel
    local playerController = uevrUtils.get_player_controller()

    -- checks and loads at the same time
    -- lets include bolt calibration within if prim/second is calibrated
    local isPrimaryCalibrated = not isdevMode and PD3AnimationController.FindinConfig(PrimaryName, "GripPose")
    local isSecondaryCalibrated = not isdevMode and PD3AnimationController.FindinConfig(SecondaryName, "GripPose")
    local isPhoneCalibrated = not isdevMode and PD3AnimationController.FindinConfig("Phone", "GripPose", "SecondaryHand")
    local isWeaponCalibrated = not isdevMode and
        PD3AnimationController.FindinConfig(PrimaryName, "ChargingHandleExtended", "Weapon")
        and PD3AnimationController.FindinConfig(SecondaryName, "ChargingHandleExtended", "Weapon")
    -- local isThrowableCalibrated = not isdevMode and PD3AnimationController.FindinConfig(ThrowableName, "GripPose")
    local namesTable = { PrimaryName, SecondaryName, "Phone" }
    local calibrationTable = { isPrimaryCalibrated, isSecondaryCalibrated, isPhoneCalibrated }

    RegisterAnimatorTick()


    -- you do realize that the current inspect anim I'm about to play will include weapon grip,mag-grip,bolt open, bolt close?

    for index, name in ipairs(namesTable) do
        local isCalibrated = calibrationTable[index]
        if not isCalibrated then
            local isSecondaryOnly = name == "Phone"
            for _, handName in pairs({ PreferredHandName, SecondaryHandName }) do
                if handName == SecondaryHandName and isSecondaryOnly then
                    -- Only secondary hand needs original pose here

                    PD3AnimationController.ApplyHandPose({
                        TargetMesh = HandModel,
                        SourceMesh = HandModel,
                        AnimSlot =
                            handName,
                        Pose = "OriginalPose",
                        PoseType = "Rotation",
                        ObjectName = name,
                        RecordOnly = true
                    })
                elseif not isSecondaryOnly then
                    PD3AnimationController.ApplyHandPose({
                        TargetMesh = HandModel,
                        SourceMesh = HandModel,
                        AnimSlot =
                            handName,
                        Pose = "OriginalPose",
                        PoseType = "Rotation",
                        ObjectName = name,
                        RecordOnly = true
                    })
                end
            end
        end
    end

    if not isPrimaryCalibrated then
        -- Set ammunition to ammo-1 so that reload can work
        local ammo = Actions:GetWeaponAmmo("Primary", "Loaded")
        Actions:SetWeaponAmmo("Primary", "Loaded", ammo ~= 0 and ammo - 1 or ammo)
        PD3AnimationController.AddToCalibrationQueue({
            HandModel,
            pawn.Mesh1PGloves,
            "Primary",
            PreferredHandName,
            SecondaryHandName,
            PrimaryName,

        }, {

            OnCompletion = function()
                uevrUtils.destroyDeferral("ObjectCalibration")
                -- CalibrationFullyDone()
            end,

            PreFire = function(startCalibration)
                if pawn.CurrentEquippableIndex ~= 0 then
                    uevr.api:dispatch_custom_event("ActivateAbility",
                        "GA_EquipPrimaryWeapon")
                end
                uevrUtils.delay(1500, function()
                    startCalibration()
                end)
            end
        })
        print("Added to queue ig")
    else
        loadConfig(PrimaryName)
    end

    if not isSecondaryCalibrated then
        -- Set ammunition to ammo-1 so that reload can work
        local ammo = Actions:GetWeaponAmmo("Secondary", "Loaded")
        Actions:SetWeaponAmmo("Secondary", "Loaded", ammo ~= 0 and ammo - 1 or ammo)

        PD3AnimationController.AddToCalibrationQueue({
                HandModel,
                pawn.Mesh1PGloves,
                "Secondary",
                PreferredHandName,
                SecondaryHandName,
                SecondaryName,
            },
            {
                OnCompletion = function()
                    uevrUtils.destroyDeferral("ObjectCalibration")
                    --    CalibrationFullyDone()
                end,
                PreFire = function(startCalibration)
                    if pawn.CurrentEquippableIndex ~= 1 then
                        uevr.api:dispatch_custom_event("ActivateAbility",
                            "GA_EquipSecondaryWeapon")
                    end
                    uevrUtils.delay(1500, function()
                        startCalibration()
                    end)
                end
            })
    else
        loadConfig(SecondaryName)
    end

    if not isPhoneCalibrated then
        PD3AnimationController.AddToCalibrationQueue({
                HandModel,
                pawn.Mesh1PGloves,
                "Phone",
                PreferredHandName,
                SecondaryHandName,
                "Phone",
            },
            {
                PreFire = function(startCalibration)
                    uevr.api:dispatch_custom_event("ActivateAbility", "GA_EquipPrimaryWeapon")
                    uevrUtils.delay(1500, startCalibration)
                end,
                OnCompletion = function()
                    uevrUtils.destroyDeferral("ObjectCalibration")
                    --  CalibrationFullyDone()
                end,
            }
        )
    end

    if not isWeaponCalibrated then
        for _, v in pairs({ Experimental.Weapons.Primary, Experimental.Weapons.Secondary }) do
            if not PD3AnimationController.FindinConfig(v.Name, "ChargingHandleExtended", "Weapon") then
                PD3AnimationController.AddToCalibrationQueue(
                    { nil, nil, v.Slot .. "Bolt", PreferredHandName, SecondaryHandName, v.Name .. "Bolt" },
                    {
                        PreFire = function(start)
                            uevr.api:dispatch_custom_event("ActivateAbility", "GA_Equip" .. v.Slot .. "Weapon")
                            uevrUtils.delay(5000, start) -- 5000 for some reason is required for AR so who cares let them all be 5000
                        end
                    })
            end
        end
    else -- already calibrated
        for _, v in pairs({ Experimental.Weapons.Primary, Experimental.Weapons.Secondary }) do
            local _, bolt = PD3AnimationController.FindinConfig(v.Name, "ChargingHandleExtended", "Weapon")
            v.BoltTravelX = bolt and bolt.ChargingHandle or nil
        end
    end

    --[[    if not isThrowableCalibrated then
                        -- Activate the throwing ability but switch to primary after calibration to immediately cancel it
                        PD3AnimationController.AddToCalibrationQueue({
                            HandModel,
                            "Throwable",
                            PreferredHandName,
                            SecondaryHandName,
                            ThrowableName
                        })
                    end]]
    -- To avoid calling Equip secondary weapon the same time as Equip  primary, create a deferral
    print("calibfinished i think")
end

--  M.updateAnimationFromMesh_Native exists smh, suppose this serves as extended functionality
-- mostly storage, custom locations, recording it  for later cause
--[[ settings = {
            settings.TargetMesh -- (Required) (Mesh that is  intended to have the pose applied to)

                settings.ObjectName --(Required, string that defines your object's name for saving/loading saved configs)

                settings.animSlot ("SecondaryHand","PrimaryHand","Weapon") (Required) (Corresponds to DefaultAnimTable's inital keys  )

                settings.Pose  (Required) (Corresponds to DefaultAnimTable[animSlot].Animations keys)

                settings.PoseType  "Location" | | "Rotation" (Required) (What do you need to apply, a location or rotation pose?)

                settings.HandedSide "RightHand" | "LeftHand" (Required when animating a hand, un-needed when not animating a hand.)

                settings.SourceMesh   (Optional) (Mostly only used when calibrating/recording(EX: VRHands recording an animation from the actual first-person animated hands)

                settings.RecordOnly (Optional) (Don't apply anything, Only record the current PoseType, useful for calibration)

                settings.OriginalGlove (Optional) (reverts to pawn.Mesh1PGloves if not set)

            settings.CustomPoseBones (Optional) (Used when you want to only use a specific set of bones instead of all, otherwise reverts to default hand bones)

            settings.preMappedBones  (Optional) (If you have a pre-recorded table set of bone deltas using captureBoneDelta )
            }]]
function PD3AnimationController.ApplyHandPose(settings)
    local TargetMesh = settings.TargetMesh
    local SourceMesh = settings.SourceMesh

    local animSlot = settings.AnimSlot
    local Pose = settings.Pose
    local objectName = settings.ObjectName
    local recordOnly = settings.RecordOnly
    local originalGlove = settings.OriginalGlove
    local customposeBones = settings.CustomPoseBones
    local preMappedBones = settings.PreMappedBones



    --  if TargetMesh and  uevrUtils.validate_object(TargetMesh) then TargetMeshBones = animation.getCachedBoneNames(TargetMesh)  end


    local OriginalHandModel = originalGlove or pawn.Mesh1PGloves
    local isObjectCalibrated = PD3AnimationController.FindinConfig(objectName)


    HandedSide = animSlot:find("Right") and "Right" or "Left"
    if HandedIndexToString(VRState.PrimaryHandIndex) == animSlot then
        animSlot = "PrimaryHand"
    elseif HandedIndexToString(VRState.SecondaryHandIndex):find(HandedSide) then
        animSlot = "SecondaryHand"
    end

    local isHandPoseCalibrated = PD3AnimationController.FindinConfig(objectName, Pose, animSlot)
    local animTable = AnimationsTable[animSlot]

    if objectName and animTable.CurrentObjectName ~= objectName and not isdevMode then
        if isObjectCalibrated then
            loadConfig(objectName, animSlot)
        else
            animTable.Animations = uevrUtils.deepCopyTable(DefaultAnimTable[animSlot].Animations)
            animTable.CurrentObjectName = objectName
        end
    end

    local PoseType = settings.PoseType or animTable.PoseType
    local PoseRecordSource = HandedSide
    local IsPoseRecorded = animTable.Animations[Pose] and next(animTable.Animations[Pose]) ~= nil or false

    local isOriginalRecorded = next(animTable.Animations["OriginalPose"]) ~= nil

    local BonesToModify = customposeBones or animation.GetFilteredBoneHierarchy(TargetMesh, defaultFingerNames, Pose)
    local MappedBones = preMappedBones or {}


    if not IsPoseRecorded and not preMappedBones then
        -- we need to immediately save the bone locations from the source/target mesh cause
        -- this function was called and pose wasn't recorded previously
        for _, ModifiableBone in ipairs(BonesToModify) do
            if (HandedSide and ModifiableBone:find(PoseRecordSource)) then
                local _, parentBoneName, deltaQuatOrPos = captureBoneDelta(SourceMesh or TargetMesh, ModifiableBone,
                    PoseType)
                local normalizedBoneName = stripSuffix(animation.findBoneFName(TargetMesh, ModifiableBone):to_string())
                    :gsub("^Right", ""):gsub("^Left", "")

                local normalizedParentName = parentBoneName and
                    stripSuffix(parentBoneName):to_string():gsub("^Right", ""):gsub("^Left", "") or nil

                -- sorry for this abomination of a combination
                table.insert(MappedBones, { normalizedBoneName, normalizedParentName, deltaQuatOrPos })
            end
        end
    elseif IsPoseRecorded and not preMappedBones then -- pose is recorded
        MappedBones = animTable.Animations[Pose]
    elseif preMappedBones then
        MappedBones = preMappedBones
    end

    animTable.IsPoseRecorded = IsPoseRecorded
    animTable.RecordOnly = recordOnly
    animTable.PoseType = PoseType or animTable.PoseType
    animTable.Mesh = TargetMesh
    animTable.Animations[Pose] = MappedBones
    -- inside ApplyHandPose, right after IsPoseRecorded is computed:
    if not recordOnly then
        animTable.IsActive = true
        animTable.StartTime = os.clock()
        animTable.ActivePose = Pose
        animTable.StartRots = {}
    else
        animTable.IsActive = false
    end

    if objectName and not isHandPoseCalibrated then
        print("SAVING POSE:", animSlot, Pose, objectName, MappedBones)
        PD3AnimationController.SaveCalibratedPose(animSlot, Pose,
            objectName, MappedBones)
    end
end

function PD3AnimationController.OnCalibrationAnimFinished(callback) callback() end

--sfunction PD3AnimationController.RegisterOnCalibrationFinished(callback) table.insert(CalibFinish, callback) end

-- Pass data exactly like your gonna call calibrateanimation

local function processCalibrationQueue()
    for objectName, objectCalibData in pairs(calibrationQueue) do
        print("stepped in")
        local data = objectCalibData["Data"]
        local hooks = objectCalibData["Hooks"]
        print("isCalibrationPlaying", isCalibrationPlaying, objectName, data[2])
        if not isCalibrationPlaying then
            if not calibWidget or not uevrUtils.validate_object(calibWidget.Root) then
                local playerController, pawn = uevrUtils.get_player_controller(), uevrUtils.get_local_pawn()
                calibWidget = PD3UI.CreateWidget("TextBlock", 2, PD3UI.colorPallete["Red"])
                pawn:DisableInput(playerController)
                QueueForGC(calibWidget.Root)
            end

            calibWidget:SetText("(INPUT IS DISABLED DURING CALIBRATION) Calibrating: " ..
                objectName .. " Slot: " .. data[3])

            print("CALIBRATION START:", objectName, data[2])
            local originalFunction = hooks.OnCompletion
            local preFireFunction = hooks.PreFire
            hooks.OnCompletion = function()
                print("CALIBRATION FINISHED:", objectName, data[2])
                calibrationQueue[objectName] = nil
                uevrUtils.delay(1500, function()
                    if originalFunction then originalFunction() end
                    print("setting it to false and calling process calib again")
                    isCalibrationPlaying = false

                    if next(calibrationQueue) == nil then
                        if calibWidget and uevrUtils.validate_object(calibWidget.Root) then calibWidget:DestroyWidget() end

                        calibWidget = nil
                        if uevrUtils.getValid(pawn) then pawn:EnableInput(uevrUtils.get_player_controller()) end
                        Experimental.VRState.IsCalibrating = false
                        RestrictAbilities(false, { "GA_Reload" })
                    elseif not Experimental.VRState.IsCalibrating then
                        RestrictAbilities(true, { "GA_Reload" })
                    end
                    processCalibrationQueue()
                end)
            end
            --[[ uevrUtils.delay(10000,function() -- Is this needed incase a calibration jams and blocks all others?
                                calibrationQueue[objectName] = nil
                                isCalibrationPlaying = false
                                            processCalibrationQueue()
                            end)    ]]
            data[#data + 1] = hooks.OnCompletion
            isCalibrationPlaying = true
            Experimental.VRState.IsCalibrating = true
            if preFireFunction then
                preFireFunction(function()
                    -- calibrateanimation wants a callback at the end, put our callback that eventually calls the caller's callback if any
                    print("We have a pre-fire that fired, we are calibrating", objectName, data[2])
                    print("we are casting:", table.unpack(data))
                    PD3AnimationController.calibrateAnimation(table.unpack(data))
                end)
            else
                print("We are skipping the prefire, we are calibrating", objectName, data[2])
                PD3AnimationController.calibrateAnimation(table.unpack(data))
            end
        end
    end
end

-- Data is exactly what calibrateanimation wants except for any callbacks
-- Hooks can contain OnCompletion = function()... and PreFire
-- prefire is used when you need to run something before
-- the calibration starts, so if you need to equip X weapon then start calibration and so on
-- the function to start the calibrateanimation is passed to prefire

function PD3AnimationController.AddToCalibrationQueue(data, hooks)
    local objectName = data[#data] -- Always at the end

    if not calibrationQueue[objectName] then
        calibrationQueue[objectName] = { Data = data, Hooks = hooks or {} }
        processCalibrationQueue()
    end -- insert by object name
end

-- Can find objects or objects.Pose
-- object in this instance is "PrimaryHand,SecondaryHand,Weapon"
function PD3AnimationController.FindinConfig(objectName, pose, object)
    local loadedConfig = getConfig()
   -- uevrUtils.print("FindInConfig called for  "..tostring(objectName).." Pose "..tostring(pose).."Object: "..tostring(object),LogLevel.Debug)
    local isValid = loadedConfig and loadedConfig[objectName] and loadedConfig[objectName] ~= "Empty"
    if pose and isValid and type(object) ~= "table" then
        if object then
            if loadedConfig[objectName][object] and loadedConfig[objectName][object]["Animations"] then
                local data = loadedConfig[objectName][object]["Animations"][pose]
                local isPoseValid = type(loadedConfig[objectName][object]["Animations"][pose]) == "table"

                    and next(loadedConfig[objectName][object]["Animations"][pose])
                if isPoseValid then
                    print("Pose is valid")
                    return true, data
                else
                    print("Pose isnt valid")
                    return false
                end
            else
                return false
            end
        end
        for i, v in pairs(hands) do
            local isPoseValid = loadedConfig[objectName]
            if loadedConfig[objectName][v] and isPoseValid
                and loadedConfig[objectName][v]
                and loadedConfig[objectName][v]["Animations"]
                and type(loadedConfig[objectName][v]["Animations"][pose]) == "table"
                and next(loadedConfig[objectName][v]["Animations"][pose]) then
            else
                --  print(" nothing found",loadedConfig[objectName],objectName,isPoseValid,   loadedConfig[objectName][v]
                --   , loadedConfig[objectName][v]["Animations"],loadedConfig[objectName][v]["Animations"][pose])
                return false
            end
        end
        return true
    end
    if isValid and not pose then
        print("true")
        return true
    else
        return false
    end
end

-- Loaded file will have DefaultAnimTable's layout except its wrapped in the object so
-- If we had an SE-5 weapon, It'd have A primaryhand animations, secondary hand animations, and Weapon animations
-- hand animations are grip/reload/boltgrip/mag-grip (rotations), etc, meanwhile Weapon is stuff like bolt open, bolt closed (locations)
function PD3AnimationController.SaveCalibratedPose(handed, poseName, objectName, boneRotationTable)
    local loadedConfig = getConfig()

    local objConfig = loadedConfig[objectName]


    if not loadedConfig[objectName] then
        loadedConfig[objectName] = uevrUtils.deepCopyTable(DefaultAnimTable)
        objConfig                = loadedConfig[objectName]
    end

    if objConfig and objConfig[handed].CurrentObjectName ~= objectName then
        objConfig[handed].CurrentObjectName =
            objectName
    end
    if not objConfig[handed].Animations then objConfig[handed].Animations = {} end


    if not loadedConfig[objectName] then loadedConfig[objectName] = uevrUtils.deepCopyTable(DefaultAnimTable) end
    objConfig[handed].Animations[poseName] = uevrUtils.deepCopyTable(boneRotationTable)

    for i, _ in pairs(DefaultAnimTable[handed].Animations) do
        if not objConfig[handed].Animations[i] then
            objConfig[handed].Animations[i] = "Empty"
        end
    end
    json.dump_file(configfileName, loadedConfig, 4)
end

return PD3AnimationController
