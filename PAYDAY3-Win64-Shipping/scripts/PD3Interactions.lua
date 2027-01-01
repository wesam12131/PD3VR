  local uevrUtils               = require("libs/uevr_utils")
  local controllers             = require("libs/controllers")
  local gestures                = require('libs/gestures')
  local SpatialIndexing         = require("SpatialIndexing")
local animation                 = require("libs/animation")
  local interactionModule       = {}
  local handPositions = {}
  local interactionSpatialIndex = nil
  local ExperimentalModule
  interactionSpatialIndex = SpatialIndexing.NewSpatialIndex("PlayerInteractions", 1500)
  function interactionModule.init(experimental)
    
    ExperimentalModule = experimental
  end

  -- Could  per-interaction canactivate get so much that it starts to lag? What about a CommonChecks flag that calls one function for common stuff with one call 
  --so it eliminates some lag?
  -- Documentation:
  --[[
  ------------------------InteractionModule Documentation:------------------------

        InteractionModule.Init()
        Initializes the interaction module (Important)
        

        InteractionModule.AddNew(ObjectName,Settings)
        Object name is self-explanatory, Its the interaction/object's name
        Settings:
        settings.Component (Component) (Detection variant) (Release detection would rely on ActivationDistance)
        (Required unless settings.Gesture is present)

        settings.ActivationDistance (Number) ( can be paired with Component)
        (Max activation Distance in UE units)
       
        settings.CanActivate -- (Function) (Required)
        This function is queried by this module to see if Ongrab can  be called
        returns Handed.Left/Handed.Right (0/1)
        
        settings.OnGrab (Function) (Required)
        Function to detect when the player grabs the component
        returns Handed.Left/Handed.Right (0/1)

        settings.Handed  (Table) (Required)
        (Consists of {handed.Right,handed.Left or only either of them})
         
        settings.Button (String?) (Optional) ( can be paired with Component)
        settings.Gesture (GestureID) (Optional) (Release detection would rely on gesture returning false)
        (Uses UEVRLib's gesture library),GestureID is derived from UEVRLib's Gesture library)

        settings.OnRelease (Function) (Optional)
        (Function to detect when the player releases the component)
        returns Handed.Left/Handed.Right (0/1)

        settings.OnHover (Function) (Optional)
        (Function to detect when the player hovers)
        returns Handed.Left/Handed.Right (0/1)

        settings.OnExitHover  (Function)(Optional)
        (Function to detect when the player stops hovering)
        returns Handed.Left/Handed.Right (0/1)

        settings.LazyLoaded (Boolean) (Optional)
        (Object goes through spatial indexing and is active when is in near-distance of player)

        settings.useControllerPos (Boolean) (Optional)
        (Substitute handPosition for controller)

        settings.Bone (String) (Optional)
        (If detection on component needs to be on a specific bone)

        settings.Dynamic (Boolean) (Optional)
        (If object is lazyloaded and moves)
         
        
        settings.DistanceRelyOnBounds  (Optional)
        Essentially, This will make it so that instead of distance checking to the component's root, it will rely on its ImportedBounds
        Comes useful in cases where you have a mag and above it is like the grip point, they can be close to mag's bound to activate mag
        and close to grip point to activate grip
        -- Should we also ensure that the hand is not clipping through for bounds?
  
      interactionModule.RemoveObject(name)
      Removes the interaction object from the module



  ------------------------InteractionObject Documentation:------------------------


  -- InteractionObject Documentation
      Interaction.OnRelease(callback)
      Interaction.OnRelease(function(Handed)
      -- Handed is whichever hand activated it
      end)

      --
        Interaction.OnGrab(callback)
      Interaction.OnGrab(function(Handed)
      -- Handed is whichever hand activated it
      end)
        Interaction:SetEnabled(boolean)
        -- Disables/enables the interaction from being checked


        Interaction:Destroy() -- Destroys the object
      ]]




  local interactionObject = { 
    Name           = nil,
    IsActive       = false,   -- Is running?

    IsGrabbed      = false,
    WasGrabbed = false,
    CanQuery       = true, -- Can run?

    Destroy        = nil,
    SetEnabled     = nil,

    OnRelease      = nil,
    OnGrab         = nil,
    OnHover        = nil,
    OnExitHover    = nil,
    lastActiveTick = nil,
    _handStates    = {
      [Handed.Right] = { IsHovered = false, IsGrabbed = false },
      [Handed.Left]  = { IsHovered = false, IsGrabbed = false },
    }
    -- _position       = nil,
    -- _objectCell = nil
  }
  local activeInteractions = {}
  local lazyInteractions = {}
  local grabCandidates = {}

  function interactionObject:SetEnabled(bool)
    self.CanQuery = bool
  end

  function interactionObject:Destroy()
    interactionModule.RemoveObject(self.Name)
  end

 local function resolveSetting(param)
  if type(param) == "function" then return param() end
  return param
 end
  -- LazyLOADING
  local cellRadius = 1000
 

  local printPrefix = "[Interactions-MNGR]"
  local function assertInteraction(settings, objectName)
    if not settings.CanActivate then
      print(printPrefix .. " Object " .. objectName .. " Does not have a canActivate function," ..
        "this interaction will never run!")
      return
    end
    if not settings.Handed or type(settings.Handed) == "table" and next(settings.Handed) == nil then
      print(printPrefix .. " Object " .. objectName .. " has no registered hands in Handed string/table" ..
        "this interaction will never run!")
      return
    end
    if settings.LazyLoaded and settings.Gesture then
      print(
        printPrefix .. " Cannot insert interaction:", objectName .. " Lazy loading is only compatible with Components!")
      return
    end
  end

  local lastLazyRefresh = nil

  interactionModule.ForceReleaseInteraction = function(objectName, handed)
    local object = activeInteractions[objectName] and activeInteractions[objectName].Object or nil
        local handState = object and  object._handStates[handed]
    if object and handState.IsGrabbed then

      if handState.IsGrabbed then
      handState.IsGrabbed = false
      handState.WasGrabbed = false
      handState.IsHovered = false
      handState.WasNear = false
      object.IsGrabbed = false
      object.IsActive = false
      if object.OnRelease then object.OnRelease(handed,true) end
      end
    end
  end

  function interactionModule.AddNew(name, settings)
    local newObject = uevrUtils.deepCopyTable(interactionObject)
    newObject.OnRelease = settings.OnRelease
    newObject.OnGrab = settings.OnGrab
    newObject.OnHover = settings.OnHover
    newObject.OnExitHover = settings.OnExitHover
    newObject.Name = name

    assertInteraction(settings, name)

    for i, v in pairs(newObject._handStates) do if not settings.Handed[i] then newObject._handStates[i] = nil end end

    if not settings.LazyLoaded then
      activeInteractions[name] = { Component = settings.Component, settings = settings, Object = newObject, Name = name }
    else
      lazyInteractions[name] = { Component = settings.Component, settings = settings, Object = newObject, Name = name }
      local component = type(settings.Component) == "function" and settings.Component() or settings.Component
      interactionSpatialIndex:InsertObject(lazyInteractions[name], component:K2_GetComponentLocation())
    end
    return newObject
  end

  function interactionModule.RemoveObject(name)
    if activeInteractions[name] then activeInteractions[name] = nil end
    if lazyInteractions[name] then
      interactionSpatialIndex:RemoveObject(lazyInteractions[name])
      lazyInteractions[name] = nil
    end
  end

  local lastUpdatedPos
  local lastNearby = {}
  local function refreshNearbyLazy(pawn)
    pawn = pawn or uevrUtils.get_local_pawn()
    if not pawn then return end
    local pawnPos = pawn.RootComponent:K2_GetComponentLocation()
    --HMDPosition = controllers.getControllerLocation(2)
    local Nearby = interactionSpatialIndex:QuerySphere(pawnPos, 1500)
    for name, object in pairs(Nearby) do
     local component = resolveSetting(object.settings.Component)
     if component then
      if object.settings.Dynamic then
        interactionSpatialIndex:UpdateObject(object, component:K2_GetComponentLocation())
      end

      -- if not lastNearby[name] then interaction.RemoveObject(name)  end
      if lazyInteractions[name] then activeInteractions[name] = lazyInteractions[name] end
      -- if not lazyInteractions[name] then interactionSpatialIndex:InsertObject(object.settings.Component, object.settings.Component:K2_GetComponentLocation()) end
    end
  end
    for name in pairs(lastNearby) do
      if not Nearby[name] then activeInteractions[name] = nil end
    end
    lastNearby = Nearby or lazyInteractions
  end

  local function processInteraction(xinputState, InteractionTable)
  --  print(isDigitalButtonPressed("RightHandShoulder"))
    local object = InteractionTable.Object
    local useControllerPos = InteractionTable.settings.useControllerPos
    local handsTable = InteractionTable.settings.Handed
    -- what is gonna be resolved next smh
    local distance = resolveSetting(InteractionTable.settings.ActivationDistance)
    local component = resolveSetting(InteractionTable.Component)
    local isUsingBone = resolveSetting(InteractionTable.settings.Bone)
    local DistanceRelyOnBounds = resolveSetting(InteractionTable.settings.DistanceRelyOnBounds)
    local RequireClearPath = resolveSetting(InteractionTable.settings.RequireClearPath)
    local button = InteractionTable.settings.Button
    local gestureID = InteractionTable.settings.Gesture
    local lazyLoaded = InteractionTable.settings.LazyLoaded
    local activationRequirement = InteractionTable.settings.CanActivate or nil
    local isToggle = InteractionTable.settings.IsToggle
    local customButtonPrediction = InteractionTable.settings.CustomButtonPrediction
    local customButtonTime = InteractionTable.settings.CustomButtonTimeThreshold
    local asset = component and DistanceRelyOnBounds and component.GetSkeletalMeshAsset and component:GetSkeletalMeshAsset()


      if InteractionTable.Component and (not component or component  ~= nil and  not uevrUtils.validate_object(component)) then return end
      if isUsingBone and not  component:DoesSocketExist(isUsingBone) then return end

 for handed, _ in pairs(handsTable) do
      local handState = InteractionTable.Object._handStates[handed]
      local isNear, handPos
      -- Optional checks like is a gesture required, is a button required, etc

      if useControllerPos  then
        handPos = controllers.getControllerLocation(handed)
      elseif not useControllerPos then
        handPos = handPositions[handed]
      end

      -- Bounds reliant check (distancerelyonbounds)
       local targetPos, boundsCenter
      if component and DistanceRelyOnBounds and asset  then
 
        local b = component:GetSkeletalMeshAsset():GetImportedBounds()
        local t = component:K2_GetComponentToWorld()
        local l = kismet_math_library:InverseTransformLocation(t, handPos)
        targetPos = kismet_math_library:TransformLocation(t, uevrUtils.vector(
          math.max(b.Origin.X - b.BoxExtent.X, math.min(l.X, b.Origin.X + b.BoxExtent.X)),
          math.max(b.Origin.Y - b.BoxExtent.Y, math.min(l.Y, b.Origin.Y + b.BoxExtent.Y)),
          math.max(b.Origin.Z - b.BoxExtent.Z, math.min(l.Z, b.Origin.Z + b.BoxExtent.Z))))
          boundsCenter = kismet_math_library:TransformLocation(t, b.Origin)
      elseif component then
        targetPos = not isUsingBone and component:K2_GetComponentLocation() or component:GetSocketLocation(animation.findBoneFName(component, isUsingBone))
      end
      
      -- Isnear should have three checks, all stack up
      --proximity AND gesture OR button) AND CanActivate
local prox = distance and targetPos and IsWithinRange(handPos, targetPos, 0, distance) or nil

        --gestures.detectGestureWithState(gestures.Gesture.UNHOLSTER_BACKOFHEAD, state, VRState.PrimaryHandIndex)
        --print("handed",handed)
         local  isGesturing =  gestureID and gestures.detectGestureWithState(gestureID, xinputState, handed,true)
        -- print(isGesturing,"isgesturing")
    

          local pressedButton = button and IsButtonPressed(button,customButtonTime,customButtonPrediction) or nil
          local heldButton    = button and IsButtonPressed(button) or nil 
  
 --  print(distance and (prox and (isGesturing or pressedButton) ) or (gestureID and isGesturing or button and pressedButton), (gestureID and isGesturing or button and pressedButton)

if distance then
    isNear = (handState.IsGrabbed and (isGesturing or heldButton))
          or (not handState.IsGrabbed and prox and (isGesturing or pressedButton))
else
    if handState.IsGrabbed then
        isNear = (gestureID and isGesturing) or (button and heldButton)
    else
        isNear = (gestureID and isGesturing) or (button and pressedButton)
    end
end
isNear = isNear and true or false

      -- Here if its on hover, declare isnear early and re use it later
      if component then -- Hover is only enabled when a component is present
      --redo
        if object.OnHover then
       local isHoverNear = IsWithinRange(handPos, targetPos, 0, distance)
    if isHoverNear and not handState.IsHovered and not handState.IsGrabbed then
            -- on hover
            handState.IsHovered = true
            object.IsHovered = true
            if object.OnHover then object.OnHover(handed) end
           elseif not isHoverNear and handState.IsHovered and not handState.IsGrabbed then
            handState.IsHovered = false
            object.IsHovered = (object._handStates[1] and object._handStates[1].IsHovered) or (object._handStates[0] and object._handStates[0].IsHovered) or false
            if object.OnExitHover then object.OnExitHover(handed) end
          end
        end
      end
      --print("IsNear",isNear,isGesturing,prox)
local wasGrabbed = handState.IsGrabbed
local canActivate = (activationRequirement and activationRequirement()) or false
      if canActivate then

        if not isNear and component then
        --  isNear = IsWithinRange(handPos, not isUsingBone and component:K2_GetComponentLocation() or
          --  component:GetSocketLocation(uevrUtils.fname_from_string(isUsingBone)), 0, distance)
            
        elseif not component then
      --    isNear = gestures.detectGestureWithState(gestures.Gesture[gestureID], xinputState, handed, true)
        end

        if isNear and not handState.IsGrabbed and (not isToggle or not handState.WasNear) then

          local key = (prox and button) and (handed .. button) or (object.Name .. handed)
          local PosPoint = boundsCenter or targetPos
          local dist = PosPoint and ((handPos.X - PosPoint.X)^2 + (handPos.Y - PosPoint.Y)^2 + (handPos.Z - PosPoint.Z)^2) or nil
                    local blocked = RequireClearPath and PosPoint and RequireClearPath:K2_LineTraceComponent(handPos, PosPoint, true, false, false,
            uevrUtils.vector(0,0,0), uevrUtils.vector(0,0,0), uevrUtils.fname_from_string(""), reusable_hit_result) == true

          if not blocked and (not dist or not grabCandidates[key] or dist < grabCandidates[key].dist) then
            grabCandidates[key] = { dist = dist, object = object, handState = handState, handed = handed }
       
          end
  
        end
      end
-- isungrabebd of gesture needs to check if the gesture was stopped first thats why it broke
local IsUngrabbed 
  -- if so, then we need to make
  -- check if istoggle
  if isToggle then
    for i,v in pairs({["Proximity"] = prox,["Gesture"] = gestureID, ["Button"] = button}) do
      if v and IsUngrabbed then
        if i == "Gesture" then
         if handState.WasGrabbed  then
          if not gestures.detectGestureWithState(gestureID, xinputState, handed)  then
            handState.WasGrabbed = false

          end
        else
          IsUngrabbed = gestures.detectGestureWithState(gestureID, xinputState, handed)
         end

        elseif i == "Proximity" then
               IsUngrabbed = IsWithinRange(handPos, targetPos, 0, distance)
          elseif i == "Button" then
            IsUngrabbed =  IsButtonPressed(button,nil,customButtonPrediction) and handState.IsGrabbed
      end
      
    end
  end
  end

--activationRequirement() 
     local releasing = not isNear
if isToggle then releasing = isNear and not handState.WasNear else releasing = not isNear end
if wasGrabbed and releasing then

          handState.IsHovered = false
          handState.IsGrabbed = false
         if not (object._handStates[1] and object._handStates[1].IsGrabbed) and not (object._handStates[0] and object._handStates[0].IsGrabbed) then
            object.IsActive = false
            object.IsGrabbed = false
          end
          object.OnRelease(handed)
  
      end

handState.WasNear = isNear and (handState.IsGrabbed or wasGrabbed or canActivate)

    end
end

  local lastnearbyLazyInteractions,state
  uevrUtils.setInterval(20, function()

    if next(lazyInteractions) ~= nil then refreshNearbyLazy(uevrUtils.get_local_pawn()) end


    if (ExperimentalModule and ExperimentalModule.VRState.BaseModel and uevrUtils.validate_object(ExperimentalModule.VRState.BaseModel)  and next(activeInteractions)) then
      local baseModel = ExperimentalModule.VRState.BaseModel
      handPositions[0] = baseModel:GetSocketLocation(animation.findBoneFName(baseModel, "LeftHandWeapon"))
      handPositions[1] = baseModel:GetSocketLocation(animation.findBoneFName(baseModel, "RightHandWeapon"))
      local state = GetLastState()
      grabCandidates = {}
      for _, tbl in pairs(activeInteractions) do
        if tbl.Object.CanQuery then
         -- if not tbl.Object._position and tbl.Component  and tbl.Component() then tbl.Object._position = tbl.Component():K2_GetComponentLocation() end
          -- Temporarily use xinput get state, later turn it into an interval function
          if state then processInteraction(state, tbl) end
        end
      end
          for _, Interaction in pairs(grabCandidates) do
          Interaction.object.IsActive = true
          Interaction.handState.IsHovered = false
          Interaction.handState.IsGrabbed = true
          Interaction.handState.WasGrabbed = true
          Interaction.object.IsGrabbed = true
          Interaction.handState.WasNear = true
          Interaction.object.OnGrab(Interaction.handed)
          Interaction.object.lastActiveTick = os.clock()
      end
    end
  end)

 






  return interactionModule
