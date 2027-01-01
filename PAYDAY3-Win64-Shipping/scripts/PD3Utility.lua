-- Global functions so no OOP needed
local uevrUtils     = require("libs/uevr_utils")
local animation     = require("libs/animation")
local controllers   = require('libs/controllers')
local PD3UserConfig = require('libs/config/PD3UserConfig')

-- traverses both regular and nested  arrays
--uverutils.IndexOf?
function FindInArray(array, value)
    for i, v in pairs(array) do
        if v == value then
            return i
        elseif (type(v)) == "table" then
            local result = FindInArray(v, value)
            if result then return result end
        end
    end
end

function SetMeshCollision(mesh, bool)
    local meshProxy

    if bool and mesh and mesh.K2_DetachFromComponent then
        mesh:K2_DetachFromComponent(1, 1, 1)
    end
    -- Static meshes are usually stripped of their physics, create a sphere to act on its behalf
    if mesh and bool then
        local sphereMesh = uevr.api:find_uobject("StaticMesh /Engine/BasicShapes/Sphere.Sphere")
        meshProxy = uevrUtils.createStaticMeshComponent(sphereMesh)
        QueueForGC(meshProxy)
        meshProxy:SetWorldScale3D(uevrUtils.vector_3f(0.03, 0.03, 0.03))
        meshProxy:K2_SetWorldLocation(mesh:K2_GetComponentLocation(), false, reusable_hit_result, false)
        SetMeshVisibility({ meshProxy }, false)
    end
  
    local finalMesh = meshProxy or mesh
    local collisionEnabled = bool == true and 2 or 0
    
    finalMesh:SetCollisionEnabled(collisionEnabled)
    finalMesh:SetSimulatePhysics(bool)
    finalMesh:SetEnableGravity(bool)
    if meshProxy then
        mesh:K2_AttachToComponent(meshProxy, "", 1, 1, 1, false)

    end


    return meshProxy or nil
end

-- Property watcher
local propertyCallbacks = {}


--uevr.api:dispatch_custom_event("ClearPropertyWatches", "")

uevr.sdk.callbacks.on_lua_event(function(eventName, data)
    if eventName ~= "OnPropertyChanged" then return end
    local target, property, newVal = data:match("^(.-)|(.-)|(.*)$")
    local callback = propertyCallbacks[target .. "|" .. property]
    if callback then callback(newVal) end
end)


-- proptype is for reflected ones that can be accessed easily
-- other stuff native, the only ones supported are the GAS stuff I need like ReplicationKey,InputPressed,ActiveCount (dont really need this one)
-- doesn't need any type or even full name, just the GAS name and the C++ will detect if its an ability or fullname
--
function OnPropertyChanged(target, property, callback)
    propertyCallbacks[target .. "|" .. property] = callback
    uevr.api:dispatch_custom_event("WatchProperty", target .. "|" .. property)
end

-- GAS Stuff
-- i have to create a whole function to detect gameplayability activations because I cant detecta defeat status SMH
-- seems like some abilities rely fully on inputpressed and don't trigger bIsActive like GA_Fire/Ga_FireDual..
-- man this sucks
-- replicationkey goes up but its inside of the struct itself, need C++ function to fetch it and I'm not even sure its worth the hassle
local GASclass = uevrUtils.get_class("Class /Script/GameplayAbilities.GameplayAbility")
local InputPressedOnlyEvents = { "GA_Fire", "SBZPlayerFireDualWieldWeaponAbility" }
local connections = {}
local isActive = {}
local cachedAbilities = {}
local objects

local function DetectGASActivation(updateCache)
    if next(connections) == nil or objects == nil then return end
    if updateCache then
        for i, obj in ipairs(objects) do
            if uevrUtils.getValid(obj) then
                
                local name = obj:get_full_name()

                if not name:find("Default__") and name:find("PersistentLevel") and name:find("BP_PlayerState") then
                    if obj:get_outer().PawnPrivate == pawn then -- ensure we only access the VR player's abilities
                        for requestedGASName, callbackTable in pairs(connections) do
   
                            if name:find(requestedGASName) and not FindInArray(cachedAbilities, obj) then
                                 
                                -- customactive is only used when the ability is active but doesn't set bIsActive to true, like GA_Fire/Ga_FireDual..
                                cachedAbilities[requestedGASName] = { object = obj, RepKey = 0, InputPressed = false, CustomActive = false }
                                local indx = FindInArray(InputPressedOnlyEvents, requestedGASName)
                                if indx then
                                    local entry = cachedAbilities[requestedGASName]
                                    local abilityName = InputPressedOnlyEvents[indx]
                                    OnPropertyChanged(abilityName, "ReplicationKey", function(newVal)
                                        entry.RepKey = tonumber(newVal)
                                        entry.RepKeyChanged = true
                                        uevrUtils.delay(50, function()
                                            entry.RepKeyChanged = false
                                        end)
                                    end)
                                    OnPropertyChanged(abilityName, "ActiveCount", function(newVal)
                                        entry.ActiveCount = tonumber(newVal) or 0
                                    end)

                                    OnPropertyChanged(abilityName, "InputPressed", function(newVal)
                                        entry.InputPressed = newVal == "1" and true or false
                                        entry.CustomActive = entry.InputPressed and entry.RepKeyChanged
    
                                    end)
                                end
                            end
                        end
                    end
                end
            end
        end
    end
    for requestedGASName, table in pairs(cachedAbilities) do
        local obj = table.object
        if uevrUtils.getValid(obj) then

          
            local callbackTable =   connections[requestedGASName]
     
                    if obj.bIsActive or cachedAbilities[requestedGASName].CustomActive or (cachedAbilities[requestedGASName].ActiveCount or 0) > 0 then

                        for GASName, entry in pairs(callbackTable) do
                            if entry.Type == "On" and  not callbackTable[GASName].wasCalled then
                                entry.Callback()
                                callbackTable[GASName].wasCalled = true
                                if callbackTable[GASName].isOnce then callbackTable[GASName] = nil end
                            end

    if entry.Type == "Continuous"  then 
        entry.Callback() 
    end

                        end
                        isActive[obj] = true
                    else
                        
                        -- reset callback's wasCalled when the GAS ability turns off
                        if isActive[obj] == true then
                            for GASName, _ in pairs(callbackTable) do
                                if callbackTable[GASName] and callbackTable[GASName].wasCalled then
                                    callbackTable[GASName].wasCalled = false
                                end
                            end
                        end
                 
                        -- Handle Type "After", when the ability turns off
                        if isActive[obj] == true then
       
                            isActive[obj] = false
                            for GASName, entry in pairs(callbackTable) do
                                if entry.Type == "After" and callbackTable[GASName] and not callbackTable[GASName].wasCalled then
                                    entry.Callback()
                                    callbackTable[GASName].wasCalled = true
                                    if callbackTable[GASName].isOnce then callbackTable[GASName] = nil end
                                end
                            end
                            -- Reset was called
                        elseif isActive[obj] == false then
                            for GASName, entry in pairs(callbackTable) do
                                if entry.Type == "After" and callbackTable[GASName] and callbackTable[GASName].wasCalled then
                                    callbackTable[GASName].wasCalled = false

                                    if callbackTable[GASName].isOnce then callbackTable[GASName] = nil end
   
                        end
                    end
                end
            end
        end
    end
end



-- types: "On" (on activation), "After" (after the ability activates and disables itself)
-- GasName: Self Explanatory
--
-- types: "On" (on activation), "After" (after the ability activates and disables itself), "Continuous" (uses activecount to verify its actually running)
--
-- isOnce, fires only once and unregisters itself
--
-- callback: callback for when the GAS registers
--
-- DeferredExistanceFunc: bool when they're unsure if the GAS ability exists yet or not
-- this will return a function for you to call when you know that the ability exists or you want to swap abilities of the same kind
-- for ex GA_Fire becoming PlayerFireDual....
-- I would have implemented polling but its a  waste of resources since this game doesn't have the best FPS in VR
-- + I don't need it
function RegisterGASActivation(GASName, type, isOnce, callback, IsDeferredExistance)
    if not objects then objects = GASclass:get_objects_matching(false) end
    if not connections[GASName] then connections[GASName] = {} end
    table.insert(connections[GASName], { Type = type, isOnce = isOnce, Callback = callback, wasCalled = false })
    DetectGASActivation(true)
    if IsDeferredExistance then
        if cachedAbilities[GASName] then

        end
    end
end

-- Has keybind been pressed recently rather than already pressed to avoid false positives?


local ButtonStates = {
    ["RightHandShoulder"] = {
        ButtonIndex = XINPUT_GAMEPAD_RIGHT_SHOULDER,
        CurrentThreshold = 0,
        LastThreshold = 0,
        Threshold = 100,
        IsPressed = false,
        LastPressed = 0
    },
    ["LeftHandShoulder"] = {
        ButtonIndex = XINPUT_GAMEPAD_LEFT_SHOULDER,
        CurrentThreshold = 0,
        LastThreshold = 0,
        Threshold = 100,
        IsPressed = false,
        LastPressed = 0
    },
    ["LeftHandTrigger"] = {
        ButtonIndex = "bLeftTrigger",
        CurrentThreshold = 0,
        LastThreshold = 0,
        Threshold = 100,
        IsPressed = false,
        LastPressed = 0
    },
    ["RightHandTrigger"] = {
        ButtonIndex = "bRightTrigger",
        CurrentThreshold = 0,
        LastThreshold = 0,
        Threshold = 100,
        IsPressed = false,
        LastPressed = 0
    },
    ["X"] = {
        ButtonIndex = XINPUT_GAMEPAD_X,
        IsPressed = false,
        LastPressed = 0
    },
    ["Y"] = {
        ButtonIndex = XINPUT_GAMEPAD_Y,
        IsPressed = false,
        LastPressed = 0
    },
    ["A"] = {
        ButtonIndex = XINPUT_GAMEPAD_A,
        IsPressed = false,
        LastPressed = 0
    },
    ["B"] = {
        ButtonIndex = XINPUT_GAMEPAD_B,
        IsPressed = false,
        LastPressed = 0
    }
}

local OnPressCallbacks = {}
-- Predict value is optional
function OnButtonPress(button, callback, predictValue)
    if not OnPressCallbacks[button] then OnPressCallbacks[button] = { Callbacks = {}, WasPressed = false } end
    table.insert(OnPressCallbacks[button].Callbacks, { prediction = predictValue, callback = callback})
end

local isVRActive
local lastPressedState = false
local currentState
-- Bug: prediction  can never happen, UEVR records only 0 or 255.....
local function trackButtonPress(XInputState)
    isVRActive = uevr.params.vr.is_hmd_active()
    if isVRActive then
        for name, State in pairs(ButtonStates) do
            if type(State.ButtonIndex) == "string" then
                State.CurrentThreshold = XInputState.Gamepad[State.ButtonIndex]
                currentState = State.CurrentThreshold > State.Threshold and true or false
                if OnPressCallbacks[name] then
                    for _, table in pairs(OnPressCallbacks[name].Callbacks) do
                        if not table.prediction and OnPressCallbacks[name].WasPressed ~= currentState then
                            table.callback()
                        end

                        if State.CurrentThreshold - State.LastThreshold > 0 then

                            if table.prediction and OnPressCallbacks[name].WasPressed ~= currentState and State.CurrentThreshold >= table.prediction then
                                table.callback()
                            end
                        end
                    end 
                    OnPressCallbacks[name].WasPressed = currentState
                end
            else
                currentState = uevrUtils.isButtonPressed(XInputState, State.ButtonIndex)
            end
            if currentState ~= State.IsPressed then
            --    uevrUtils.print(print("Button state changed "..name.." "..tostring(State.ButtonIndex).." "..tostring(currentState)),LogLevel.Debug)
                State.IsPressed = currentState
                if State.IsPressed then State.LastPressed = os.clock() end
            end


            State.LastThreshold = State.CurrentThreshold
        end
    else
        return false
    end
end

function GetButtonIndex(name)
    return ButtonStates[name] and ButtonStates[name].ButtonIndex
end

function GetButtonLastPressed(button)
    local buttonState = ButtonStates[button]
    return buttonState.LastPressed
end

-- Button is a string taken from ButtonStates  table  in PD3Utility
--
--Custom time is when you need to check if it was recently pressed
--
-- CustomPrediction value makes it so that it will fire right when the non-digital button is at the value you set

function IsButtonPressed(button, customTime, customPrediction)
    local buttonState = ButtonStates[button]
    if buttonState then
        if buttonState.LastPressed and buttonState.IsPressed then
            if customPrediction and (buttonState.LastThreshold - buttonState.CurrentThreshold >= 0 and buttonState.CurrentThreshold < customPrediction) then return false end
            if customTime and (customTime and os.clock() - buttonState.LastPressed > customTime) then return false end

            return true
        else
            return false
        end
    else
        print("button invalid/unregistered")
        return nil
    end
end

-- Calculate controller velocity
local controllersVelocity = {
    [Handed.Left] = {
        Velocity = nil,
        LastRecordedPos = nil,
        History = {},
        PeakVelocity = nil
    },
    [Handed.Right] = {
        Velocity = nil,
        LastRecordedPos = nil,
        History = {},
        PeakVelocity = nil
    }

}
function GetControllerVelocity(handed, PeakOnly)
    local table =   controllersVelocity[handed]
    if table then
    if not PeakOnly then return table.Velocity end

    if not table.Velocity then return nil end
 -- We are on a genuine tight  frame budget so like only calculate peak when requested
    local now = os.clock()
    local peak, peakSq = nil, -1
    for _, tbl in pairs(table.History) do
        if now - tbl.T <= 0.3
           and tbl.vec.X * table.Velocity.X + tbl.vec.Y * table.Velocity.Y + tbl.vec.Z * table.Velocity.Z > 0 then
            local sq = tbl.vec.X * tbl.vec.X + tbl.vec.Y * tbl.vec.Y + tbl.vec.Z * tbl.vec.Z
            if sq > peakSq then peak, peakSq = tbl.vec, sq end
        end
    end
    return peak and { X = peak.X, Y = peak.Y, Z = peak.Z } or nil
end

end
-- TODO: prefill the table of v.History with 32 instead of constantly setting them
local historyTemplate = {vec = {X=0,Y=0,Z=0},T=0}
local function trackVelocity(delta)
    if not delta or delta <= 0 then return end
    for i, v in pairs(controllersVelocity) do
        local pos = controllers.getControllerLocation(i)
        if pos and pos.X == pos.X  then -- something about nan check 
            if v.LastRecordedPos then
                local PosDelta = kismet_math_library:Subtract_VectorVector(pos, v.LastRecordedPos)
                local currentVelocity = kismet_math_library:Divide_VectorFloat(PosDelta, delta)
                local magnitude = math.min(
                    (math.abs(currentVelocity.X) + math.abs(currentVelocity.Y) + math.abs(currentVelocity.Z)) / 5, 1.2)
                v.Velocity = kismet_math_library:Multiply_VectorFloat(currentVelocity, magnitude)

            end
                v.LastRecordedPos = pos
        end
        if v.Velocity then
            v.Nxt = ((v.Nxt or 0) % 32) + 1
            local slot = v.History[v.Nxt]
            if not slot then
                v.History[v.Nxt] = uevrUtils.deepCopyTable(historyTemplate)
                slot = v.History[v.Nxt]
            end
            slot.vec.X, slot.vec.Y, slot.vec.Z, slot.T = v.Velocity.X, v.Velocity.Y, v.Velocity.Z, os.clock()
        end
    end
end
--Wrapper for uevrUtils.registerPostEngineTickCallback/registerPreEngineTickCallback
-- It simply aclls the OG function except it keeps track of all the callbacks you make in one table, and gives you a callback to cancel on command if needed
-- ticktypes: pre,post
local engineTicks = {}
function RegisterEngineTick(EngineTickType, Name, callback, priority)
    local EngineTickType =  EngineTickType and EngineTickType:lower()
    
    if  EngineTickType ~= "pre" and EngineTickType ~= "post" then uevrUtils.print("RegisterEngineTick failed on "..Name," , engine tick type has to be either pre or post, case-insensitive") return end
   if engineTicks[Name] then uevrUtils.unregisterUEVRCallback(engineTicks[Name].EngineTickType.."EngineTick", engineTicks[Name].callback) end


    local wrappedFunc
    wrappedFunc = function(eng, dt)
        local result = callback(eng, dt) 
        if result == false then
            uevrUtils.unregisterUEVRCallback(EngineTickType .. "EngineTick", wrappedFunc)
            engineTicks[Name] = nil
        end
    end
    engineTicks[Name] = {callback = wrappedFunc,EngineTickType = EngineTickType}


    uevrUtils.registerUEVRCallback(EngineTickType.."EngineTick",wrappedFunc, priority)
end

function DeRegisterEngineTicks()
    for _, tbl in pairs(engineTicks) do
        uevrUtils.unregisterUEVRCallback(tbl.EngineTickType.."EngineTick",tbl.callback)
    end
    engineTicks = {}
end

---

function ClearCallbacks()
    -- Clear GAS connections
    cachedAbilities, isActive, connections, objects = {}, {}, {}, nil
    -- Clear propertyWatchers (OnPropertyChanged)
    uevr.api:dispatch_custom_event("ClearPropertyWatches", "") -- clear any OnPropertyChanged checks
    -- Clear  OnPressCallbacks
    OnPressCallbacks = {}

    -- Clear Engine ticks
    DeRegisterEngineTicks()
end

-- Visibility stuff
local ParentVisibility = {}
function BindMeshVisibilityToParent(parent, meshes, options)
    if not ParentVisibility[parent] then ParentVisibility[parent] = {} end
local list = ParentVisibility[parent]
-- remove any prev invalid meshes/duplicates    
for i = #list, 1, -1 do     
    if not uevrUtils.validate_object(list[i].mesh) then  
     table.remove(list, i)
   end 
end
for _, v in pairs(meshes) do
    for i = #list, 1, -1 do
        if list[i].mesh == v then table.remove(list, i) end
    end
end

    for i, v in pairs(meshes) do
        table.insert(list, {
            mesh    = v,
            reverse = options and options.reverse == true or false,
        })
    end
    return true
end

function ResetBindedMeshes()
    ParentVisibility = {}
end

-- Custom binding is when you want X binded meshes to follow the parent's but also need to set another mesh to be the opposite
-- for example, if I binded a weapon to a scope and a mag, the player ejected a mag
-- then unequipped his weapon, and equipped it, I want to exclude the mag this time but keep the scope

function SetMeshVisibility(Meshes, isVisible, CustomBinding)
    -- // SetRenderInTop pass is the main one that makes an object visible in  PD3 VR
    -- hence why most first attempts at getting this game to show the model didn't work I guess
    local originalVisibility = isVisible
    for _, Mesh in pairs(Meshes) do
        -- set original hide if we set hide previously for a custom binding
        if isVisible ~= originalVisibility then isVisible = originalVisibility end

        if type(Mesh) == "table" and Mesh.mesh then
            if Mesh.reverse then isVisible = not isVisible end
            Mesh = Mesh.mesh
        end
        if Mesh.SetHiddenInGame then Mesh:SetHiddenInGame(isVisible ~= true, true) end
        if Mesh.SetVisibility then Mesh:SetVisibility(isVisible == true, true) end
        if Mesh.SetOwnerNoSee then Mesh:SetOwnerNoSee(false) end
        if Mesh.SetRenderInTopPass then Mesh:SetRenderInTopPass(isVisible ~= true) end
        if Mesh.SetRenderInMainPass then Mesh:SetRenderInMainPass(isVisible == true) end

        local RegisteredChildren = ParentVisibility[Mesh]
        if RegisteredChildren then
            SetMeshVisibility(RegisteredChildren, isVisible or false)
            --  elseif  FindInArray(ParentVisibility)
        end
                if CustomBinding then
            for customBind, v in pairs(CustomBinding) do
                SetMeshVisibility({ v }, customBind)
            end
        end
    end
end

-- Bone is table
function SetBoneVisibility(Mesh,Bone, isVisible)
   
        if type(Bone) == "table" then
            for i,v in pairs(Bone)  do
                if isVisible then
                    -- use anim.findbonefname for caching?
                Mesh:UnHideBoneByName(uevrUtils.fname_from_string(v))
                else
        Mesh:HideBoneByName(uevrUtils.fname_from_string(v))
                end
            end
                
            end
        end


-- VR pose getting, mostly for optimization
-- not used anymore, controllers.getControllerLocation / rotation works well  anyways cause it runs K2_GetComponentLocation on the controller object itself
local devices = {
    [0] = "get_right_controller_index",
    [1] = "get_left_controller_index",
    [2] = "get_hmd_index"
}
local reusables = {}

-- **This function needs a reasonable collection time so please be considerable**
--
--  **first parameter is: 0 is RightController, 1 is LeftController, 2 is HMD**
--
-- **Second parameter is a string ID you give this call so that  UEVR_Vector3f, UEVR_Quaternionf can be reused and not put weight on GC**
--
-- ** third parameter can be get_pose,get_standing_origin**
--
-- **fourth parameter can  be a table consisting of what data you want: {"Position"} or {"Rotation"} or both**
function getDevicePose(type, reusableID, method, ...)
    local deviceIndexFunction = devices[type]
    local dataRequested = ...
    local device_position, device_rotation, device_index
    local isPositionRequested = FindInArray(dataRequested, "Position")
    local isRotationRequested = FindInArray(dataRequested, "Rotation")
    if deviceIndexFunction then
        if reusables[reusableID] then
            device_position, device_rotation, device_index = reusables[reusableID][1], reusables[reusableID][2],
                reusables[reusableID][3]
        elseif reusableID and not reusables[reusableID] or not reusableID then
            -- nil them out early so we don't make useless copies of unused values like if rotation isn't requested throughout
            -- nevermind, maybe later but now get pose requests them both
            device_position = UEVR_Vector3f.new()
            device_rotation = UEVR_Quaternionf.new()
            device_index = uevr.params.vr[deviceIndexFunction]()
            -- store if requested
            if reusableID then reusables[reusableID] = { device_position, device_rotation, device_index } end
        end

        if method == "get_standing_origin" then
            uevr.params.vr.get_standing_origin(device_position)                     -- fills in the previous variables
        elseif method == "get_pose" then
            uevr.params.vr.get_pose(device_index, device_position, device_rotation) -- fills in the previous variables
        end
        if not isPositionRequested then device_position = nil elseif not isRotationRequested then device_rotation = nil end

        return { Position = device_position, Rotation = device_rotation }
    else
        print("Device does not exist/ is not supported")
        return nil
    end
end

-- useful functions
local activeLoops = {}
function loopUntil(name, timeout, callback, isDeactivationOnly)
    activeLoops[name] = true
    uevrUtils.createDeferral(name, timeout, function()
        if activeLoops[name] then
            local returnValue = callback()
            if returnValue == false then
                if not isDeactivationOnly then
                    uevrUtils.destroyDeferral(name)
                    return
                elseif isDeactivationOnly then
                    activeLoops[name] = false
                    return
                end
            end
            uevrUtils.updateDeferral(name)
        else -- Called from another source, restart the loop
            activeLoops[name] = true
            uevrUtils.updateDeferral(name)
        end
    end)
    uevrUtils.updateDeferral(name)
end

function IsWithinRange(pos1, pos2, min, max)
    -- // mostly Unreal engine positions that need / 100 to be normalized to values like 1 or 3 etc
    local distance = uevrUtils.distanceBetween(pos1, pos2) / 100

    if distance >= min and distance <= max then
        return true
    else
        return false
    end
end

local lastRestriction
function AreAbilitiesRestricted()
    return lastRestriction or false
end

function RestrictAbilities(bool, customAbilities)
    if customAbilities then
        uevr.api:dispatch_custom_event("Restrict", serializeTable(customAbilities, bool))
        return
    else
        local autoReload = PD3UserConfig.Settings["AutoReload"]
        local abilities =
            not autoReload and {
                --"GA_Reload",
                "GA_Melee",
                --    "GA_PlayerEndCycleReload",
                "GA_EquipPlacableAbility",
              --  "SBZEquipAutoAbility",
              "GA_PlayerTarget_C",
              --    "	SBZPlayerViewTargetAbility",
                "GA_PlayerEmote_C",
              --  "SBZEquipConsumableAbility",
                --  "SBZEquipNextGadgetAbility",
                --  "GA_EquipPrimaryWeapon",
                -- "GA_EquipSecondaryWeapon",
                "GA_EquipNextWeapon_C",
                "GA_EquipPreviousWeapon_C",
                "GA_EquipPlacableAbility_C",
                "GA_ThrowItem_C" }
            or {
                "GA_Melee"
                , "GA_EquipPlacableAbility",
             --   "SBZEquipAutoAbility",
             "GA_PlayerTarget_C",
                "GA_PlayerEmote_C",
                 --  "SBZPlayerViewTargetAbility",
                "SBZEquipConsumableAbility",
                "GA_EquipNextWeapon_C",
                "GA_EquipPreviousWeapon_C",
                -- "SBZEquipNextGadgetAbility",
                --"GA_EquipPrimaryWeapon",
                --  "GA_EquipSecondaryWeapon",
                "GA_ThrowItem_C",
                "GA_EquipPlacableAbility_C" }

                --GA_Request_ThePunch_C /Game/DLCs/00110-DLCPPFool/Gameplay/Abilities/GA_Request_ThePunch.Default__GA_Request_ThePunch_C

                --SBZRequestEquipOverkillWeaponAbility /Script/Starbreeze.Default__SBZRequestEquipOverkillWeaponAbility
                --SBZRequestSawAbility /Script/Starbreeze.Default__SBZRequestSawAbility
                --SBZRequestThePunchAbility /Script/Starbreeze.Default__SBZRequestThePunchAbility
        -- Certain stuff should be disconnected from the restrictions because they're user choice
         uevr.api:dispatch_custom_event("Restrict", serializeTable(abilities, bool))
        -- Reset  abilities that change per user config or per gun like shotgun disabling  endcycle
            uevr.api:dispatch_custom_event("Restrict", serializeTable({ "GA_PlayerEndCycleReload" }, false))
        uevr.api:dispatch_custom_event("Restrict", serializeTable({ "GA_Reload" }, not autoReload))
        lastRestriction = bool
    end
end

-- Methods can be: None,Visibility,Scale
-- None would immediately destroy it after
-- Visibility method  makes it invisibleand despawns it after X time (unimplmented)
-- scale would slowly shrsink the object (unimplemented)
function ScheduleActorDespawn(Actor, time, Method)
    if Method == "None" then
        uevrUtils.delay(time * 1000, function()
         if not uevrUtils.validate_object(Actor) then return end

            if Actor:get_class():get_full_name():find("Component") then
                uevrUtils.detachAndDestroyComponent(Actor, false)
            else
                uevrUtils.destroy_actor(Actor)
            end
        end)
    end
    if Method == "Visibility" then
      
    end
end

function GetUserActionKeybind(actionName, type)
    if type == "Keyboard" then
        local SBZUserSettings = PD3UserConfig.getSBZUserSettings()

        return SBZUserSettings:GetPrimaryKeyboardBinding(actionName, 1.0).KeyName:to_string()
    end
    --SBZGamepadBindingsManager /Engine/Transient.SBZGameEngine.PD3_GameInstance_C.SBZGamepadBindingsManager
    --SBZUserSettings:GetPrimaryKeyboardBinding("ToolEquip", 1.0)
end

-- Get binded
--[[function RecordCurrentHandRotations()
    register_key_bind("F6", function()
        local BonesToRecord = { "Index", "Thumb", "Pinky", "Middle", "Ring", "Flexor", "Extensor" }
        local MappedBones = {}
        local OriginalGloves = pawn.Mesh1PGloves
        local VRHandModelBones = animation.getCachedBoneNames(VRHandModel)
        for i, ModelBoneName in ipairs(VRHandModelBones) do
            for _, ModifiableBone in pairs(BonesToRecord) do
                if ModelBoneName:find(ModifiableBone) and (Handed and ModelBoneName:find(Handed)) then
                    local OriginalBoneName = animation.findBoneFName(OriginalGloves, ModelBoneName)

                    local parentBoneName = animation.FindBoneParentFromCache(OriginalGloves, OriginalBoneName)

                    local parentRotAtCapture = OriginalGloves:GetSocketRotation(parentBoneName)
                    local fingerRotAtCapture = OriginalGloves:GetSocketRotation(OriginalBoneName)

                    local parentQuat = quatFromRotatorVec(parentRotAtCapture)
                    local fingerQuat = quatFromRotatorVec(fingerRotAtCapture)
                    local deltaQuat = quatMultiply(quatConjugate(parentQuat), fingerQuat)

                    MappedBones[animation.findBoneFName(VRHandModel, ModelBoneName)] = { parentBoneName, deltaQuat }
                end
            end
        end

        for i, v in MappedBones do
            print(i, v[1], v[2])
        end
    end)
end
]]
-- prints bones of x mesh
function dumpBonesOfMesh(mesh)
    print("Started bone dump of:", mesh:get_fname():to_string())
    for _, v in pairs(animation.getBoneNames(mesh)) do
        print(v)
    end
    print("Ended bone dump of:", mesh:get_fname():to_string())
end

-- Queues an object for cleanup on script reset or level change
local GCQueue = {}
local Registered = 0
local Skipped = 0
local Destroyed = 0
function QueueForGC(queue)
    if type(queue) == "table" then
        for i, v in pairs(queue) do
            if type(v) ~= "userdata" then   uevrUtils.print("Key" ..tostring(v).."index: "..tostring(i).. "Is not userdata",LogLevel.Warning) end
            table.insert(GCQueue, v)
            Registered = Registered + 1
        end
    else
        table.insert(GCQueue, queue)
    end
end

function DestroyGCQueue()
--    Destroyed = 0
    UEVR_UObjectHook.activate()
    for i, v in pairs(GCQueue) do
        if v and  uevrUtils.validate_object(v) then
            local className = v:get_class():get_full_name()
            if className:find("Component") then
                uevrUtils.detachAndDestroyComponent(v, false)
            elseif className:find("Actor") then
                uevrUtils.destroy_actor(v)
            elseif className:find("Widget") then
            v:RemoveFromParent()
            else
        --        Skipped = Skipped + 1
         --   goto continue
        end
       --     Destroyed = Destroyed + 1
         --   ::continue::
        else -- already invalid, we are still clearing the table at the end so don't remove it
       -- ::continue::
   --  Skipped = Skipped + 1

        end
       -- print("Registered Objects:",Registered," Skipped:",Skipped,"Destroyed:",Destroyed)
    end
    GCQueue = {}
end

function DumpObjClass(obj)
    local struct = obj:get_class()
    print(struct)
    local field = obj.get_children and obj:get_children()
    for i = 0, 100, 1 do
        local field_name = field and field:get_fname() or nil
        field = field and field:get_next() or nil
        print(field_name)
    end
end

function HandedIndexToString(handed)
    if handed ~= 0 and handed ~= 1 then uevrUtils.print("HandedIndexToString was handed a value of: "..type(handed),LogLevel.Error) end
    if handed == 0 then return "LeftHand" else return "RightHand" end
end

lastState = nil
-- convienent when you don't want to do a whole loop to get a one time state
function GetLastState()
    return lastState
end

uevr.sdk.callbacks.on_xinput_get_state(function(retval, user_index, state)
      if user_index ~= 0 then return end
    lastState = state
end)
function autoCreateMesh(mesh, options, customType)
    local propType = uevrUtils.validate_object(mesh) and mesh:get_class():get_fname():to_string() or mesh:get_full_name()
    local customType = customType
    local newMesh
    if customType == "PoseableMesh" and propType:find("StaticMesh") then -- incompatible, revert to static
        propType = "StaticMesh"
    elseif customType == "SkeletalMesh" and propType:find("StaticMesh") then
        propType = "StaticMesh"
    elseif customType then
        propType = customType
    end
    if propType:find("StaticMesh") then
        local IsAsset = mesh.StaticMesh and mesh.StaticMesh:get_class():get_fname():to_string() or
            mesh:get_class():get_fname():to_string() == "StaticMesh"
        if IsAsset then mesh = mesh.StaticMesh or mesh else mesh = mesh.StaticMesh.StaticMesh end
        newMesh = uevrUtils.createStaticMeshComponent(mesh, options or {})
    elseif propType:find("SkeletalMesh") then
        newMesh = uevrUtils.createSkeletalMeshComponent(mesh.SkeletalMesh, options or {})
    elseif propType:find("PoseableMesh") then
        newMesh = uevrUtils.createPoseableMeshFromSkeletalMesh(mesh, options or {})
    end
    -- print("result ", newMesh)
    return newMesh
end

-- 3 months in and I just realized that prediction never worked, uevr or whatever make it a 0 or 255 button instant, no inbetween
-- great work to me for being gaslit

uevrUtils.registerOnInputGetStateCallback(function(retval, user_index, state)
      if user_index ~= 0 then return end
    trackButtonPress(state)


end, 0)

uevrUtils.registerPostEngineTickCallback(function(_, delta)
        trackVelocity(delta)
        DetectGASActivation()
    end)

-- serializes a table, used for  lua to C++ communication
function serializeTable(LuaTable, additionalParam)
    local str = table.concat(LuaTable, ",")
    if type(additionalParam) == "table" then
        for i, v in pairs(additionalParam or {}) do
            str = str .. "|" .. tostring(v)
        end
    elseif type(additionalParam) == "boolean" then
        str = str .. "|" .. tostring(additionalParam)
    end
    return str
end

-- Attaches a sphere to socket on the supplied mesh (only resets after disabling the caller + script reset )
function VisualizeSocket(mesh, socketString)
    local socketFName = uevrUtils.fname_from_string(socketString)
    local sphere = nil
    local attached_target = mesh
    sphere = uevrUtils.createStaticMeshComponent("StaticMesh /Engine/EngineMeshes/Sphere.Sphere")
    sphere:SetCollisionEnabled(0)
    sphere:SetWorldScale3D(uevrUtils.vector(0.02, 0.02, 0.02))
    sphere:SetVisibility(true)
    sphere:SetHiddenInGame(false)
    SetMeshVisibility({ sphere }, true)

    sphere:K2_AttachToComponent(
        mesh,
        socketFName,
        2,
        2,
        1,
        true
    )
    QueueForGC(sphere)
end

function degToRad(d) return d * math.pi / 180 end

function radToDeg(r) return r * 180 / math.pi end

function quatFromRotatorVec(rot)
    -- print(rot.x,rot.X,rot.Pitch,"bom")
    local pitch, yaw, roll = degToRad(rot.Pitch or rot.x or 0), degToRad(rot.Yaw or rot.y or 0),
        degToRad(rot.Roll or rot.z or 0)

    local cr, sr = math.cos(roll * 0.5), math.sin(roll * 0.5)
    local cp, sp = math.cos(pitch * 0.5), math.sin(pitch * 0.5)
    local cy, sy = math.cos(yaw * 0.5), math.sin(yaw * 0.5)
    return {
        x = sr * cp * cy - cr * sp * sy,
        y = cr * sp * cy + sr * cp * sy,
        z = cr * cp * sy - sr * sp * cy,
        w = cr * cp * cy + sr * sp * sy,
    }
end

function quatMultiply(a, b)
    return {
        w = a.w * b.w - a.x * b.x - a.y * b.y - a.z * b.z,
        x = a.w * b.x + a.x * b.w + a.y * b.z - a.z * b.y,
        y = a.w * b.y - a.x * b.z + a.y * b.w + a.z * b.x,
        z = a.w * b.z + a.x * b.y - a.y * b.x + a.z * b.w,
    }
end

 function quatNlerp(a, b, t)
    local s = (a.w*b.w + a.x*b.x + a.y*b.y + a.z*b.z) < 0 and -1 or 1 -- take the short way round
    local w, x, y, z = a.w + (b.w*s - a.w)*t, a.x + (b.x*s - a.x)*t, a.y + (b.y*s - a.y)*t, a.z + (b.z*s - a.z)*t
    local n = math.sqrt(w*w + x*x + y*y + z*z)
    return { w = w/n, x = x/n, y = y/n, z = z/n }
end

function quatConjugate(q) return { x = -q.x, y = -q.y, z = -q.z, w = q.w } end

function quatToRotatorVec(q)
    local roll = math.atan(2 * (q.w * q.x + q.y * q.z), 1 - 2 * (q.x * q.x + q.y * q.y))
    local sinp = 2 * (q.w * q.y - q.z * q.x)
    local pitch = math.abs(sinp) >= 1 and (sinp >= 0 and math.pi / 2 or -math.pi / 2) or math.asin(sinp)
    local yaw = math.atan(2 * (q.w * q.z + q.x * q.y), 1 - 2 * (q.y * q.y + q.z * q.z))
    return uevrUtils.rotator(radToDeg(pitch), radToDeg(yaw), radToDeg(roll))
end

local function GetPalmSurfacePoint(mesh, handPrefix)
    local weapon = mesh:GetSocketLocation(
        uevrUtils.fname_from_string(handPrefix .. "HandWeapon")
    )

    local middle

    if handPrefix == "Right" then
        middle = mesh:GetSocketLocation(
            uevrUtils.fname_from_string("RightHandMiddle1")
        )
    else
        middle = mesh:GetSocketLocation(
            uevrUtils.fname_from_string("LeftInHandMiddle")
        )
    end

    local extensor = mesh:GetSocketLocation(
        uevrUtils.fname_from_string(handPrefix .. "HandExtensor")
    )

    local flexor = mesh:GetSocketLocation(
        uevrUtils.fname_from_string(handPrefix .. "HandFlexor")
    )

    local center = weapon + (middle - weapon) * 0.5

    local palmDir = flexor - extensor
    local thickness = palmDir:length()

    if thickness <= 0.001 then
        return center
    end

    palmDir = kismet_math_library:Divide_VectorFloat(
        palmDir,
        thickness
    )

    local surfaceOffset = kismet_math_library:Multiply_VectorFloat(
        palmDir,
        thickness * 0.5
    )

    return center + surfaceOffset
end

local function GetHandContactPoint(mesh, handed, boneA, boneB, blend)
    if boneA == "PalmSurface" then
        return GetPalmSurfacePoint(mesh, handed)
    end

    if not boneA or boneA == "" then return nil end

    local a = mesh:GetSocketLocation(uevrUtils.fname_from_string(boneA))

    if not boneB or boneB == "" then return a end

    local b = mesh:GetSocketLocation(uevrUtils.fname_from_string(boneB))

    blend = blend or 0.5

    return a + (b - a) * blend
end
function CalculateDynamicHandOffset(
    mesh,
    handed,
    parentAttachment,
    socketName,
    handBoneName,
    contactBoneA,
    contactBoneB,
    blend
)
    if not mesh or not parentAttachment then
        return { 0, 0, 0 }
    end

    local contactLoc = GetHandContactPoint(
        mesh,
        handed,
        contactBoneA,
        contactBoneB,
        blend
    )

    if not contactLoc then
        return { 0, 0, 0 }
    end

    local socket = uevrUtils.fname_from_string(socketName)
    local hand = uevrUtils.fname_from_string(handBoneName)

    local socketTransform =
        parentAttachment:GetSocketTransform(socket, 0)

    local handLoc =
        mesh:GetSocketLocation(hand)

    local handToContactWS =
        contactLoc - handLoc

    local contactVectorInSocket =
        kismet_math_library:InverseTransformDirection(
            socketTransform,
            handToContactWS
        )

    return {
        -contactVectorInSocket.X,
        -contactVectorInSocket.Y,
        -contactVectorInSocket.Z
    }
end

function AttachHandAccurate(handed, mesh, parentAttachment, socketName, rot, pos, handBoneName, contactBoneA,
                            contactBoneB,
                            blend)
    if not mesh or not parentAttachment then return end

    -- Normalize rotation back to 0 cause IK has to rotate both hands to fit each hand (ikconfig)
    --, right hand is {} left hand is
     rot = rot or handed == 0 and { 0, 102.5, 0 } or { 0, 102.5, -180 }
    pos = pos or { 0, 0, 0 }
    handBoneName = handBoneName or "LeftHand"

    uevrUtils.executeUEVRCallbacks(
        "on_accessory_attach",
        handed,
        parentAttachment,
        socketName,
        2,
        pos,
        rot
    )

    -- No contact bone = wrist directly on target
    if not contactBoneA or contactBoneA == "" then return end

    uevrUtils.delay(100, function()
        if not mesh or not parentAttachment then return end

        local offset = CalculateDynamicHandOffset(
            mesh,
            HandedIndexToString(handed):find("Right") and "Right" or "Left",
            parentAttachment,
            socketName,
            handBoneName,
            contactBoneA,
            contactBoneB,
            blend
        )
        for i, v in pairs(offset) do offset[i] = offset[i] + pos[i] end

        uevrUtils.executeUEVRCallbacks(
            "on_accessory_attach",
            handed,
            parentAttachment,
            socketName,
            2,
            offset,
            rot
        )
    end)
end

function GetGripFacingRot(mesh, weapon, gripBoneName, handBoneName, forwardFromName, forwardToName, normalFromName,
                          normalToName, ikEndRot)

    local hand = uevrUtils.fname_from_string(handBoneName)
    local forwardFrom = uevrUtils.fname_from_string(forwardFromName)
    local forwardTo = uevrUtils.fname_from_string(forwardToName)
    local normalFrom = uevrUtils.fname_from_string(normalFromName)
    local normalTo = uevrUtils.fname_from_string(normalToName)
    local grip = uevrUtils.fname_from_string(gripBoneName)

    local handLoc = mesh:GetSocketLocation(hand)
    local forwardFromLoc = mesh:GetSocketLocation(forwardFrom)
    local forwardToLoc = mesh:GetSocketLocation(forwardTo)
    local normalFromLoc = mesh:GetSocketLocation(normalFrom)
    local normalToLoc = mesh:GetSocketLocation(normalTo)
    local gripLoc = weapon:GetSocketLocation(grip)


    local palmForward = forwardToLoc - forwardFromLoc
    local palmNormal = normalToLoc - normalFromLoc


    local palmWorldRot = kismet_math_library:MakeRotFromXZ(palmForward, palmNormal)
    local handWorldRot = mesh:GetSocketRotation(hand)
    local gripWorldRot = weapon:GetSocketRotation(grip)


    local zero = uevrUtils.vector(0, 0, 0)
    local one = uevrUtils.vector(1, 1, 1)
    local zeroRot = uevrUtils.rotator(0, 0, 0)

    local handWorldTransform = kismet_math_library:MakeTransform(zero, handWorldRot, one)
    local palmWorldTransform = kismet_math_library:MakeTransform(zero, palmWorldRot, one)

    local palmRelativeToHand = kismet_math_library:ComposeTransforms(
        palmWorldTransform,
        kismet_math_library:InvertTransform(handWorldTransform)
    )

    local palmRelativeRot = kismet_math_library:TransformRotation(palmRelativeToHand, zeroRot)


    local desiredPalmWorld = kismet_math_library:MakeTransform(zero, gripWorldRot, one)

    local desiredHandWorld = kismet_math_library:ComposeTransforms(
        kismet_math_library:InvertTransform(palmRelativeToHand),
        desiredPalmWorld
    )

    local desiredFinalHandRot = kismet_math_library:TransformRotation(desiredHandWorld, zeroRot)


    local ikEndRotation = uevrUtils.rotator(ikEndRot[1], ikEndRot[2], ikEndRot[3])


    local ikTransform = kismet_math_library:MakeTransform(zero, ikEndRotation, one)
    local inverseIKTransform = kismet_math_library:InvertTransform(ikTransform)
    local inverseIKRot = kismet_math_library:TransformRotation(inverseIKTransform, zeroRot)



    local controllerTargetWorldRot = kismet_math_library:ComposeRotators(
        inverseIKRot,
        desiredFinalHandRot
    )


    local gripTransform = weapon:GetSocketTransform(grip, 0)

    local localRot = kismet_math_library:InverseTransformRotation(
        gripTransform,
        controllerTargetWorldRot
    )


    -- Reconstruct what accessory code should turn it into.
    local reconstructedControllerWorld = kismet_math_library:ComposeRotators(
        localRot,
        gripWorldRot
    )


    -- Reconstruct what UEVRLib IK should theoretically produce.
    local compToWorld = mesh:K2_GetComponentToWorld()

    local reconstructedControllerCS = kismet_math_library:InverseTransformRotation(
        compToWorld,
        reconstructedControllerWorld
    )


    local predictedFinalHandCS = kismet_math_library:ComposeRotators(
        ikEndRotation,
        reconstructedControllerCS
    )



    local predictedFinalHandWorld = kismet_math_library:TransformRotation(
        compToWorld,
        predictedFinalHandCS
    )


    local predictionError = kismet_math_library:NormalizedDeltaRotator(
        predictedFinalHandWorld,
        desiredFinalHandRot
    )


   -- print("===================================================\n")

    return { localRot.Pitch, localRot.Yaw, localRot.Roll }
end
