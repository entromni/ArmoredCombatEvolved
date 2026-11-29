ACE.DefineIRSTClass("DIR-IRST", {
	name = "Infrared Search and Track",
	type = "IRST",
	desc = "The Infra-Red Search and Track (IRST) is a device which can detect targets by their heat. Has a limited range but the IRST will not alert to its opponent if he's being tracked unlike tracking radars, being useful for stealth applications."
} )

ACE.DefineIRST("Small-IRST", {
	name			= "Small IRST Device",
	ent				= "ace_irst",
	desc			= "A small IRST device used by fighter jets to track the heat of its target.",
	model			= "models/props_lab/monitor01b.mdl",
	class			= "DIR-IRST",
	weight			= 400,
	viewcone		= 15,				--sets the cone of this radar in degrees. this represents the half of the total cone, so 15 means 30 degrees in total

	--Sensor specifications. These are game balance choices, not data from a real device.
	noiseirradiance		= 5e-6,		--W/m^2. Noise equivalent irradiance. Lower is more sensitive.
	detectionsnr		= 5,		--Minimum amplitude SNR to report a target.
	angularresolution	= 1,		--Degrees. Scales the random angle noise.
	calibrationerror	= 0.1,		--Degrees, 1-sigma per axis. Fixed bias per track that does not average out.
	trackacceleration	= 5,		--Deg/s^2, 1-sigma. Higher follows manoeuvres faster but smooths less.
	trackmemory			= 1,		--Seconds a track is remembered after the target is lost.
	acepoints = 450
} )
