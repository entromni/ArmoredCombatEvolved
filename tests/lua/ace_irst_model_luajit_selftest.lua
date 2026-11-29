local root = assert(arg[1], "usage: ace_irst_model_luajit_selftest.lua <ACE repo>")

local V = {}
V.__index = V
local function Vector(x, y, z) return setmetatable({ x = x or 0, y = y or 0, z = z or 0 }, V) end
V.__add = function(a, b) return Vector(a.x + b.x, a.y + b.y, a.z + b.z) end
V.__sub = function(a, b) return Vector(a.x - b.x, a.y - b.y, a.z - b.z) end
V.__mul = function(a, s) return Vector(a.x * s, a.y * s, a.z * s) end
V.__div = function(a, s) return Vector(a.x / s, a.y / s, a.z / s) end
function V:Dot(b) return self.x * b.x + self.y * b.y + self.z * b.z end
function V:Length() return math.sqrt(self:Dot(self)) end
function V:GetNormalized() return self / self:Length() end

assert(loadfile(root .. "/lua/acf/server/sv_irst_model.lua"))()
local Model = ACE.IRSTModel

local count = 0
local function check(condition, label)
	count = count + 1
	assert(condition, label)
end
local function near(a, b, tolerance, label)
	check(math.abs(a - b) <= tolerance * math.abs(b), ("%s: got %g, expected %g"):format(label, a, b))
end

local intensity = Model.RadiantIntensity(1, 80, 20)
near(intensity, 5.670374e-8 * (353.15 ^ 4 - 293.15 ^ 4) / math.pi, 1e-9, "intensity")
near(Model.RadiantIntensity(2, 80, 20), 2 * intensity, 1e-9, "area is linear")
check(Model.RadiantIntensity(1, 20, 20) == 0, "ambient target has no contrast")
check(Model.RadiantIntensity(1, -10, 20) == 0, "colder target is clamped")

near(Model.SignalToNoise(intensity, 800, 5e-6), 4 * Model.SignalToNoise(intensity, 1600, 5e-6), 1e-9, "inverse square")
near(Model.AngleNoise(1, 10), 1 / (math.sqrt(2) * 10), 1e-9, "angle noise")

local size = Vector(2, 3, 4)
local f, r, u = Vector(1, 0, 0), Vector(0, 1, 0), Vector(0, 0, 1)
near(Model.ProjectedBoxArea(size, f, r, u, f), 12, 1e-9, "front face")
near(Model.ProjectedBoxArea(size, f, r, u, r), 8, 1e-9, "side face")
near(Model.ProjectedBoxArea(size, f, r, u, u), 6, 1e-9, "top face")

math.randomseed(1)
local sum, squares, samples = 0, 0, 100000
for _ = 1, samples do
	local g = Model.Gaussian()
	sum, squares = sum + g, squares + g * g
end
check(math.abs(sum / samples) < 0.02, "gaussian mean")
near(squares / samples, 1, 0.03, "gaussian variance")

-- RMS error of raw and filtered measurements for a line of sight turning at a constant rate
local function run(rateDeg, sigmaDeg)
	local sigma, dt = math.rad(sigmaDeg), 0.1
	local track
	local raw, filtered, n = 0, 0, 0
	for i = 1, 600 do
		local a = math.rad(rateDeg) * i * dt
		local truth = Vector(math.cos(a), math.sin(a), 0)
		local side = Vector(-math.sin(a), math.cos(a), 0)
		local measured = (truth + side * (Model.Gaussian() * sigma) + u * (Model.Gaussian() * sigma)):GetNormalized()
		track = Model.UpdateTrack(track, measured, sigma ^ 2, math.rad(5), i * dt)
		if i > 100 then
			raw = raw + (measured - truth):Length() ^ 2
			filtered = filtered + (track.direction - truth):Length() ^ 2
			n = n + 1
		end
	end
	return math.sqrt(raw / n), math.sqrt(filtered / n)
end

for _, case in ipairs({ { 0, 0.14 }, { 5, 0.14 }, { 20, 0.14 }, { 5, 0.01 } }) do
	local raw, filtered = run(case[1], case[2])
	print(("rate %g deg/s, noise %g deg: raw RMS %.4f deg, filtered %.4f deg"):format(case[1], case[2], math.deg(raw), math.deg(filtered)))
	check(filtered < raw, "filter reduces error")
end

local state = Model.UpdateTrack(nil, f, 1e-6, 0.1, 1)
check(Model.UpdateTrack(state, r, 1e-6, 0.1, 1).direction == f, "zero time step is ignored")

print(("ACE IRST model self-test: PASS (%d assertions)"):format(count))
