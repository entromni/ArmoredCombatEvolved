--- IRST sensor model: radiometry, measurement noise and angle tracking.
-- Sensor specifications live in the IRST definitions (acf/shared/radars/radar_irst.lua).

ACE = ACE or {}
ACE.IRSTModel = ACE.IRSTModel or {}

local Model = ACE.IRSTModel

local STEFAN_BOLTZMANN = 5.670374e-8 -- W/(m^2*K^4)
local KELVIN_OFFSET = 273.15

--- Definition fields every IRST must provide.
Model.SpecFields = {
	"noiseirradiance",
	"detectionsnr",
	"angularresolution",
	"calibrationerror",
	"trackacceleration",
	"trackmemory"
}

--- Radiant intensity of a surface above an ambient background.
-- Approximation: blackbody, Lambertian, integrated over all wavelengths.
-- Real IR sensors only see certain bands, and emissivity is not modelled.
-- @param area number Visible area in m^2.
-- @param temperature number Surface temperature in Celsius.
-- @param ambient number Background temperature in Celsius.
-- @return number Contrast intensity in W/sr, never negative.
function Model.RadiantIntensity(area, temperature, ambient)
	local target = (temperature + KELVIN_OFFSET) ^ 4
	local background = (ambient + KELVIN_OFFSET) ^ 4

	return area * STEFAN_BOLTZMANN * math.max(target - background, 0) / math.pi
end

--- Signal to noise ratio of a point target. Atmospheric loss is not modelled.
-- @param intensity number Contrast intensity in W/sr.
-- @param range number Distance in m.
-- @param noiseIrradiance number Sensor noise equivalent irradiance in W/m^2.
-- @return number Linear (amplitude) SNR.
function Model.SignalToNoise(intensity, range, noiseIrradiance)
	return intensity / (math.max(range, 1) ^ 2 * noiseIrradiance)
end

--- Random 1-sigma error of one angle measurement, per axis.
-- With amplitude SNR this is resolution / (sqrt(2) * SNR), which equals
-- resolution / sqrt(2 * power SNR).
-- @param resolution number Sensor angular resolution in degrees.
-- @param snr number Linear (amplitude) SNR.
-- @return number Standard deviation in degrees.
function Model.AngleNoise(resolution, snr)
	return resolution / (math.sqrt(2) * snr)
end

--- Zero mean, unit variance normal sample (Box-Muller).
-- @return number Sample.
function Model.Gaussian()
	return math.sqrt(-2 * math.log(1 - math.random())) * math.cos(2 * math.pi * math.random())
end

--- Area of an oriented box as seen from a direction.
-- A bounding box overestimates the area of most models.
-- @param size Vector Box dimensions along forward, right and up, in m.
-- @param forward Vector Unit forward axis.
-- @param right Vector Unit right axis.
-- @param up Vector Unit up axis.
-- @param direction Vector Unit view direction.
-- @return number Projected area in m^2.
function Model.ProjectedBoxArea(size, forward, right, up, direction)
	return size.y * size.z * math.abs(forward:Dot(direction))
		+ size.x * size.z * math.abs(right:Dot(direction))
		+ size.x * size.y * math.abs(up:Dot(direction))
end

local function RemoveRadial(vector, direction)
	return vector - direction * vector:Dot(direction)
end

--- Advances a constant angular rate Kalman filter on a world space line of sight.
-- Angles are small enough per step to treat the error as lying on the tangent plane.
-- @param track table|nil Previous state, or nil to start a track.
-- @param measured Vector Measured unit direction.
-- @param variance number Measurement variance per axis in rad^2.
-- @param acceleration number Expected unmodelled angular acceleration, 1-sigma, in rad/s^2.
-- @param time number Current time in s.
-- @return table Updated state. Its direction field is the filtered unit direction.
function Model.UpdateTrack(track, measured, variance, acceleration, time)
	if not track then
		return { direction = measured, time = time, pp = variance }
	end

	local dt = time - track.time
	if dt <= 0 then return track end

	-- Two point initialisation: the second measurement provides the first rate.
	if not track.rate then
		local first = track.pp

		track.rate = RemoveRadial((measured - track.direction) / dt, measured)
		track.direction = measured
		track.pp = variance
		track.pv = variance / dt
		track.vv = (first + variance) / dt ^ 2
		track.time = time

		return track
	end

	local q = acceleration ^ 2
	local predicted = track.direction + track.rate * dt
	local pp = track.pp + 2 * dt * track.pv + dt ^ 2 * track.vv + q * dt ^ 4 / 4
	local pv = track.pv + dt * track.vv + q * dt ^ 3 / 2
	local vv = track.vv + q * dt ^ 2

	local innovation = pp + variance
	local gainPosition = pp / innovation
	local gainRate = pv / innovation
	local residual = measured - predicted

	local direction = (predicted + residual * gainPosition):GetNormalized()

	track.direction = direction
	track.rate = RemoveRadial(track.rate + residual * gainRate, direction)
	track.pp = (1 - gainPosition) * pp
	track.pv = (1 - gainPosition) * pv
	track.vv = vv - gainRate * pv
	track.time = time

	return track
end
