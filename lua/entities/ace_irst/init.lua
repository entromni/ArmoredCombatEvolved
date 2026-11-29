AddCSLuaFile("cl_init.lua")
AddCSLuaFile("shared.lua")

include("shared.lua")

local deg, acos = math.deg, math.acos
local Clamp = math.Clamp
local insert = table.insert
local TraceHull = util.TraceHull
local RadarTable = ACE.Weapons.Radars

function ENT:Initialize()

	self.ThinkDelay			= 0.1
	self.StatusUpdateDelay	= 0.6
	self.LastStatusUpdate	= CurTime()
	self.Active				= false

	self.Inputs	= WireLib.CreateInputs( self, {
		"Active (Activates the IRST)",
		"Cone (Sets the view cone angle of the IRST)"
	})

	self.Outputs = WireLib.CreateOutputs( self, {
		"Detected (Returns 1 if the IRST is detecting at least one target)",
		"Angle (Returns an array of angles towards the detected targets) [ARRAY]",
		"EffHeat (Returns an array of the hottest temperature seen on each detected target) [ARRAY]",
		"ID (Returns an array of unique IDs for each target that can be used to track a specific contraption) [ARRAY]",
		"SNR (Returns an array of signal to noise ratios of the detected targets) [ARRAY]",
		"AngleSigma (Returns an array of the 1-sigma noise in degrees of each raw angle measurement) [ARRAY]"
	})

	self.OutputData = {
		Detected		= 0,
		Angle			= {},
		EffHeat			= {},
		ID				= {},
		SNR				= {},
		AngleSigma		= {}
	}

	self.Heat               = ACE.AmbientTemp
	self.HeatAboveAmbient   = 10 -- Passed to ACE.InfraredHeatFromProp

	self.MinViewCone        = 2

	self.NextLegalCheck     = ACE.CurTime + math.random(ACE.Legal.Min, ACE.Legal.Max) -- give any spawning issues time to iron themselves out
	self.Legal              = true
	self.LegalIssues        = ""

	self.TargetDetected		= false

	self.Tracks = {}
	self.NextDebugPrint = 0
	self:SetActive(ACE_GetDefaultActiveInputState(self))
	self:UpdateOverlayText()

end

function ACE_MakeIRST(Owner, Pos, Angle, Id)

	if not Owner:CheckLimit("_ace_missileradar") then return false end

	Id = Id or "Small-IRST"

	local radar = RadarTable[Id]
	if not radar then return false end

	for _, Field in ipairs(ACE.IRSTModel.SpecFields) do
		if not isnumber(radar[Field]) then
			ErrorNoHalt("[ACE | ERROR]- IRST definition " .. Id .. " is missing numeric field " .. Field .. "\n")
			return false
		end
	end

	local IRST = ents.Create("ace_irst")

	if IsValid(IRST) then

		IRST:SetAngles(Angle)
		IRST:SetPos(Pos)

		IRST.Model				= radar.model
		IRST.Weight				= radar.weight
		IRST.ACFName			= radar.name
		IRST.ICone				= radar.viewcone	--Note: intentional. --Recorded initial cone
		IRST.Cone				= IRST.ICone
		IRST.MaxViewCone        = IRST.ICone
		IRST.ACEPoints			= radar.acepoints or 0.9

		IRST.Spec = {}
		for _, Field in ipairs(ACE.IRSTModel.SpecFields) do
			IRST.Spec[Field] = radar[Field]
		end

		IRST.Id					= Id
		IRST.Class				= radar.class

		IRST:Spawn()

		IRST:CPPISetOwner(Owner)

		IRST:SetNWNetwork()
		IRST:SetModelEasy(radar.model)
		IRST:UpdateOverlayText()

		Owner:AddCount( "_ace_missileradar", IRST )
		Owner:AddCleanup( "acemenu", IRST )

		return IRST
	end

	return false
end
list.Set( "ACFCvars", "ace_irst", {"id"} )
duplicator.RegisterEntityClass("ace_irst", ACE_MakeIRST, "Pos", "Angle", "Id" )

function ENT:SetNWNetwork()
	self:SetNWString( "WireName", self.ACFName )
end

function ENT:SetModelEasy(mdl)

	self:SetModel( mdl )
	self.Model = mdl

	self:PhysicsInit( SOLID_VPHYSICS )
	self:SetMoveType( MOVETYPE_VPHYSICS )
	self:SetSolid( SOLID_VPHYSICS )

	local phys = self:GetPhysicsObject()
	if IsValid(phys) then
		phys:SetMass(self.Weight)
	end

end

function ENT:TriggerInput( inp, value )
	if inp == "Active" then
		self:SetActive(ACE_GetDefaultActiveInputState(self, value))
	elseif inp == "Cone" then
		if value > 0 then
			self.Cone = Clamp(value / 2, self.MinViewCone ,self.MaxViewCone )
		else
			self.Cone = self.ICone
		end

		self:UpdateOverlayText()
	end
end

function ENT:SetActive(active)

	active = active and true or false

	if self.Active == active then
		self:UpdateOverlayText()

		return
	end

	self.Active = active

	if active  then
		self.Heat = ACE.AmbientTemp + 40
	else
		WireLib.TriggerOutput( self, "Detected"	, 0 )
		WireLib.TriggerOutput( self, "Angle", {} )
		WireLib.TriggerOutput( self, "EffHeat", {} )
		WireLib.TriggerOutput( self, "ID", {} )
		WireLib.TriggerOutput( self, "SNR", {} )
		WireLib.TriggerOutput( self, "AngleSigma", {} )

		self.Tracks = {}

		self.OutputData.Detected = 0
		self.OutputData.Angle = {}
		self.OutputData.EffHeat = {}
		self.OutputData.ID = {}
		self.OutputData.SNR = {}
		self.OutputData.AngleSigma = {}

		self.Heat = ACE.AmbientTemp
	end

	self:UpdateOverlayText()

end

local function GetAngleBetweenVectors(v1, v2)
	return deg(acos(Clamp(v1:Dot(v2), -1, 1)))
end

local LOSTraceData = {
	mask = MASK_SOLID_BRUSHONLY,
	mins = vector_origin,
	maxs = vector_origin,
}

local UNITS_PER_METER = 39.37

local DebugCvar = CreateConVar("ace_irst_debug", "0", FCVAR_NONE, "Print IRST signal values once per second.", 0, 1)

local function VisibleArea(Ent, Direction)
	local Size = (Ent:OBBMaxs() - Ent:OBBMins()) / UNITS_PER_METER

	return ACE.IRSTModel.ProjectedBoxArea(Size, Ent:GetForward(), Ent:GetRight(), Ent:GetUp(), Direction)
end

-- Adds up the contrast intensity of a set of { [Entity] = temperature } heat sources.
-- Returns total intensity, intensity weighted position, hottest temperature and total emitting area.
-- Self shadowing and overlap between sources are not modelled.
local function MeasureSources(Sources, SelfPos)
	local Total, Hottest, Area = 0, ACE.AmbientTemp, 0
	local WeightedPos = Vector(0, 0, 0)

	for Ent, Temperature in pairs(Sources) do
		local Pos = Ent:WorldSpaceCenter()
		local EntArea = VisibleArea(Ent, (Pos - SelfPos):GetNormalized())
		local Intensity = ACE.IRSTModel.RadiantIntensity(EntArea, Temperature, ACE.AmbientTemp)

		if Intensity > 0 then
			Total = Total + Intensity
			WeightedPos = WeightedPos + Pos * Intensity
			Area = Area + EntArea
			Hottest = math.max(Hottest, Temperature)
		end
	end

	if Total <= 0 then return 0 end

	return Total, WeightedPos / Total, Hottest, Area
end

-- Every entity on the contraption that has a temperature, plus motion heating on the baseplate.
local function ContraptionSources(Contraption, Base, HeatAboveAmbient)
	local Sources = {}

	for _, Ent in ipairs(Contraption:GetACEHotEnts() or {}) do
		if IsValid(Ent) then
			Sources[Ent] = math.max(Ent.Heat, ACE.AmbientTemp)
		end
	end

	local BasePhys = Base:GetPhysicsObject()

	if IsValid(BasePhys) and BasePhys:IsMoveable() then
		local MotionHeat = ACE.InfraredHeatFromProp(Base, HeatAboveAmbient)

		if MotionHeat > 0 then
			Sources[Base] = (Sources[Base] or ACE.AmbientTemp) + MotionHeat
		end
	end

	return Sources
end

-- Measures one candidate and appends it to Results if the sensor can detect it.
function ENT:DetectTarget(Key, ID, Sources, Frame, Results)
	local Spec = self.Spec
	local Model = ACE.IRSTModel

	local Intensity, Pos, Hottest, Area = MeasureSources(Sources, Frame.Pos)
	if Intensity <= 0 then return end

	local PosDiff = Pos - Frame.Pos
	local Direction = PosDiff:GetNormalized()

	if GetAngleBetweenVectors(Direction, Frame.Forward) >= self.Cone then return end

	local Distance = PosDiff:Length()
	local Range = Distance / UNITS_PER_METER
	local SNR = Model.SignalToNoise(Intensity, Range, Spec.noiseirradiance)

	if SNR < Spec.detectionsnr then return end

	LOSTraceData.start = Frame.Pos
	LOSTraceData.endpos = Pos

	if TraceHull(LOSTraceData).Hit then return end

	local Sigma = Model.AngleNoise(Spec.angularresolution, SNR)
	local SigmaRad = math.rad(Sigma)

	-- Two perpendicular axes across the line of sight
	local Across = Direction:Angle()
	local Right, Up = Across:Right(), Across:Up()

	local Measured = (Direction + Right * (Model.Gaussian() * SigmaRad) + Up * (Model.Gaussian() * SigmaRad)):GetNormalized()

	local Entry = self.Tracks[Key]

	if not Entry then
		local BiasRad = math.rad(Spec.calibrationerror)
		Entry = { BiasX = Model.Gaussian() * BiasRad, BiasY = Model.Gaussian() * BiasRad }
		self.Tracks[Key] = Entry
	end

	Entry.State = Model.UpdateTrack(Entry.State, Measured, SigmaRad ^ 2, math.rad(Spec.trackacceleration), Frame.Time)
	Entry.LastSeen = Frame.Time

	local Reported = (Entry.State.direction + Right * Entry.BiasX + Up * Entry.BiasY):GetNormalized()

	-- Same sign convention as before: the negated local angle towards the target
	local FinalAngle = -self:WorldToLocalAngles(Reported:Angle())
	FinalAngle.r = 0

	debugoverlay.Line(Frame.Pos, Pos, 0.2, Color(255, 0, 0))
	debugoverlay.Line(Frame.Pos, Frame.Pos + Reported * Distance, 0.2, Color(0, 255, 0))

	if Frame.Debug then
		local ErrorDeg = GetAngleBetweenVectors(Reported, Direction)

		print(string.format("[ACE IRST %d] ID %d  range %.0f m  area %.2f m^2  hottest %.0f C  intensity %.1f W/sr  SNR %.1f  noise %.3f deg  error %.3f deg",
			self:EntIndex(), ID, Range, Area, Hottest, Intensity, SNR, Sigma, ErrorDeg))
	end

	local InsertionIndex = ACE_GetBinaryInsertIndex(Results.Distances, Distance)

	insert(Results.Distances, InsertionIndex, Distance)
	insert(Results.Angle, InsertionIndex, FinalAngle)
	insert(Results.EffHeat, InsertionIndex, Hottest)
	insert(Results.ID, InsertionIndex, ID)
	insert(Results.SNR, InsertionIndex, SNR)
	insert(Results.AngleSigma, InsertionIndex, Sigma)
end

function ENT:CleanupIRTracks(Time)
	for Key, Entry in pairs(self.Tracks) do
		if Time - Entry.LastSeen > self.Spec.trackmemory then
			self.Tracks[Key] = nil
		end
	end
end

function ENT:ScanForContraptions()
	local Time = CurTime()
	local Frame = {
		Pos = self:GetPos(),
		Forward = self:GetForward(),
		Time = Time,
		Debug = DebugCvar:GetBool() and Time >= self.NextDebugPrint
	}

	if Frame.Debug then self.NextDebugPrint = Time + 1 end

	local Results = { Distances = {}, Angle = {}, EffHeat = {}, ID = {}, SNR = {}, AngleSigma = {} }
	local SelfContraption = self:CFW_GetContraption()

	for Contraption in pairs(CFW.Contraptions) do
		if Contraption == SelfContraption then continue end

		local Base = Contraption:GetACEBaseplate()
		if not IsValid(Base) then continue end

		local Sources = ContraptionSources(Contraption, Base, self.HeatAboveAmbient)

		self:DetectTarget(Contraption, ACE_GetContraptionIndex(Contraption), Sources, Frame, Results)
	end

	local Creatures = player.GetAll()
	table.Add(Creatures, ents.FindByClass("npc_*"))

	for _, Creature in ipairs(Creatures) do
		if not IsValid(Creature) then continue end

		self:DetectTarget(Creature, -1, { [Creature] = ACE.CreatureTemp }, Frame, Results)
	end

	self:CleanupIRTracks(Time)

	self.TargetDetected = #Results.ID > 0

	local OutputData = self.OutputData
	OutputData.Detected = self.TargetDetected and 1 or 0
	WireLib.TriggerOutput( self, "Detected", OutputData.Detected )

	for _, Name in ipairs({ "Angle", "EffHeat", "ID", "SNR", "AngleSigma" }) do
		OutputData[Name] = Results[Name]
		WireLib.TriggerOutput( self, Name, Results[Name] )
	end
end

function ENT:UpdateStatus()
	self.Status = self.Active and "On" or "Off"
end

function ENT:Think()

	local curTime = CurTime()

	-- Legal check system
	if ACE.CurTime > self.NextLegalCheck then

		self.Legal, self.LegalIssues = ACE_CheckLegal(self, self.Model, math.Round(self.Weight,2), nil, true, true)
		self.NextLegalCheck = ACE.Legal.NextCheck(self.legal)

		local shouldBeActive = ACE_GetDefaultActiveInputState(self)

		if self.Active ~= shouldBeActive then
			self:SetActive(shouldBeActive)
		end

	end

	if self.Active and self.Legal then
		self:ScanForContraptions()
	end

	if (self.LastStatusUpdate + self.StatusUpdateDelay) < curTime then
		self:UpdateStatus()
		self.LastStatusUpdate = curTime
	end

	self:UpdateOverlayText()

	self:NextThink(curTime + self.ThinkDelay)
	return true
end

function ENT:UpdateOverlayText()
	local cone		= self.Cone
	local status	= self.Status or "Off"
	local detected  = status ~= "Off" and self.TargetDetected or false

	local txt = "Status: " .. status

	txt = txt .. "\n\nView Cone: " .. math.Round(cone * 2, 2) .. " deg"

	if detected then
		txt = txt .. "\n\nTarget Detected!"
	end

	if not self.Legal then
		txt = txt .. "\n\nNot legal, disabled for " .. math.ceil(self.NextLegalCheck - ACE.CurTime) .. "s\nIssues: " .. self.LegalIssues
	end

	self:SetOverlayText(txt)
end
