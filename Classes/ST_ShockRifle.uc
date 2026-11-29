// ===============================================================
// Stats.ST_ShockRifle: ShockRifle with ping compensation
// ===============================================================

class ST_ShockRifle extends ShockRifle;

var IGPlus_WeaponImplementation WImp;
var WeaponSettingsRepl WSettings;

var float yMod;
var vector CDO;

var ST_ShockProj LocalDummy;
var vector PendingSmokeLocation;

var float NextDetFireTS;
// The time the last shot was due and the interval that followed it, for the
// shot clock the server corrects (bbPlayer.IGPlus_DetSyncShotClock).
var float DetShotDueTS;
var float DetShotInterval;
var vector IGPlus_OwnDiscBeamEnd; // client: our own disc, where this beam met it
var bool IGPlus_bNextRifle; // NextSDOM: shot records, Fire Time Order and the hit line of the NextIG rifle

// The NextIG rifle's reach (ST_SuperShockRifle): the whole map.
const IGPLUS_NEXT_BEAM_RANGE = 100000.0;

simulated final function WeaponSettingsRepl FindWeaponSettings() {
	local WeaponSettingsRepl S;

	foreach AllActors(class'WeaponSettingsRepl', S)
		return S;

	return none;
}

simulated final function WeaponSettingsRepl GetWeaponSettings() {
	if (WSettings != none)
		return WSettings;

	WSettings = FindWeaponSettings();
	return WSettings;
}

simulated function bool IsPingCompEnabled() {
	local WeaponSettingsRepl WS;

	WS = GetWeaponSettings();
	return WS != None && WS.bEnablePingCompensation;
}

simulated function bool IsDetActive() {
	return Level.NetMode != NM_Standalone
		&& IsPingCompEnabled()
		&& bbPlayer(Owner) != none;
}

// One owner's deterministic state must never transfer to the next
// (dropped weapons are reused as pickups — SpawnCopy returns self).
simulated function DetResetDeterministicState() {
	NextDetFireTS = 0.0;
	DetShotDueTS = 0.0;
	DetShotInterval = 0.0;
}

function GiveTo(Pawn Other) {
	DetResetDeterministicState();
	Super.GiveTo(Other);
}

function DropFrom(vector StartLocation) {
	DetResetDeterministicState();
	Super.DropFrom(StartLocation);
}

simulated function float PrimaryShotInterval() {
	return FClamp(10.0 / (21.0 * (0.30 + 0.30 * FireAdjust)), 0.05, 2.0);
}

simulated function float AltShotInterval() {
	return FClamp(10.0 / (24.0 * (0.40 + 0.40 * FireAdjust)), 0.05, 2.0);
}

// Deterministic step processing — called from bbPlayer.IGPlus_DetProcessStep.
// Returns true to suppress legacy fire, even if no shot is produced.
simulated function bool DetProcessStep(
	float StepTS,
	rotator StepView,
	vector StepLoc,
	bool bFireHeld,
	bool bAltHeld,
	bool bForceFire,
	bool bForceAlt,
	bool bServerSide,
	optional bool bClientPredictedStep
) {
	local bool bAlt;
	local bbPlayer BP;
	local int FireMode;
	local float Interval;

	if (!bClientPredictedStep)
		return true;

	BP = bbPlayer(Owner);
	if (BP == none)
		return true;
	FireMode = BP.IGPlus_DetIntervalShotDue(
		StepTS, bFireHeld, bAltHeld, bForceFire, bForceAlt,
		PrimaryShotInterval(), AltShotInterval(), NextDetFireTS, Interval);
	if (FireMode == 0)
		return true;
	bAlt = FireMode == 2;

	// Our client can be without the ammo of a new life's rifle at its first
	// shot. The server's count decides, so we fire with it, or the server's
	// shot has no beam here.
	if ((AmmoType != none && AmmoType.AmmoAmount > 0) || (bServerSide == false && AmmoType == none)) {
		// Fire-anim length from stock mesh data; see bbPlayer.IGPlus_DetNoteShot.
		// Primary is capped at 0.5: legacy IG+ NormalFire ran a 0.5s fallback
		// timer that always beat the 0.71s Fire1 anim, so 0.5 is the old feel.
		if (bAlt)
			BP.IGPlus_DetNoteShot(StepTS, 0.52);
		else
			BP.IGPlus_DetNoteShot(StepTS, 0.50);
		if (bServerSide)
			HandleDetServerFire(bAlt, StepView, StepLoc);
		else
			HandleDetClientFire(bAlt, StepView, StepLoc);
		// No fire state here, so neither Finish() nor Idle's Begin runs — the
		// stock post-shot switch happens here. Must follow the shot: the switch
		// sets bChangeWeapon, which suppresses the fire anim.
		if (bServerSide && AmmoType.AmmoAmount <= 0)
			BP.IGPlus_DetHandleOutOfAmmo(self);
	} else if (bServerSide) {
		BP.IGPlus_DetHandleOutOfAmmo(self);
	}

	DetShotDueTS = NextDetFireTS;
	DetShotInterval = Interval;
	NextDetFireTS = class'bbPlayer'.static.IGPlus_DetNextShotTS(StepTS, NextDetFireTS, Interval);
	return true;
}

simulated function HandleDetClientFire(bool bAlt, rotator StepView, vector StepLoc) {
	local bbPlayer BP;
	local bool bOwnDisc;

	BP = bbPlayer(Owner);

	bPointing = true;
	if (bRapidFire || (FiringSpeed > 0))
		BP.PlayRecoil(FiringSpeed);
	if (Affector != none)
		Affector.FireEffect();
	BP.ClientInstantFlash(-0.4, vect(450, 190, 650));

	if (bAlt) {
		PlayAltFiring();
		BP.IGPlus_NoteOwnBall(None, Level.TimeSeconds);
		if (BP.ClientWeaponSettingsData.bShockProjectileUseClientSideAnimations)
			ClientSpawnAltProjectileEffects(true, StepView, StepLoc);
		BP.IGPlus_SKPredictShockBall(IGPlus_ShotStart(StepView, StepLoc), StepView);
	} else {
		PlayFiring();
		bOwnDisc = IGPlus_OwnDiscOnBeam(BP, StepView, StepLoc);
		if (IGPlus_ClientBeam(BP))
			ClientTraceFire(true, StepView, StepLoc, bOwnDisc);
		else
			BP.IGPlus_OwnBallVerdict = 0; // nothing drawn here: the server's trace decides
		if (bOwnDisc && BP.IGPlus_PredictsDiscBoost())
			BP.IGPlus_DetTloc.IGPlus_DetPredictBoost(GetWeaponSettings().ShockBeamMomentum * 60000.0 * vector(StepView));
	}
}

// Deterministic translocator: does this beam meet our own disc on our screen?
// The shot's move carries the verdict (bbPlayer.IGPlus_DetOwnBeamMode) and
// the server follows it, so the beam ends at the disc and the disc is pushed
// on both machines or on neither.
simulated function bool IGPlus_OwnDiscOnBeam(bbPlayer BP, rotator AimRot, vector AimLoc) {
	local vector X, Y, Z, StartTrace;
	local float MaxDist;
	local ST_TranslocatorTarget D;

	if (BP.IGPlus_DetTranslocator == false || BP.IGPlus_DetTloc == None)
		return false;
	D = BP.IGPlus_DetTloc.IGPlus_DetLocalDisc;
	if (D == None || D.bDeleteMe)
		return false;

	yModInit();
	GetAxes(AimRot, X, Y, Z);
	StartTrace = AimLoc + CDO + yMod * Y + FireOffset.Z * Z;
	MaxDist = IGPlus_BeamReach(StartTrace, StartTrace + 10000.0 * X);
	BP.IGPlus_DetOwnBeamMode = 1;
	if (class'ST_Translocator'.static.IGPlus_RayHitsCylinder(StartTrace, X, MaxDist, D.Location,
			D.CollisionRadius, D.CollisionHeight) == false)
		return false;
	// Our own ball in front takes the beam (ClientTraceFire's combo).
	if (BP.IGPlus_PredictiveShockCombos()
		&& IGPlus_ClientOwnBall(BP, StartTrace, X, (D.Location - StartTrace) dot X) != None)
		return false;

	BP.IGPlus_DetOwnBeamMode = 2;
	IGPlus_OwnDiscBeamEnd = D.Location;
	return true;
}

function HandleDetServerFire(bool bAlt, rotator StepView, vector StepLoc) {
	local Pawn PawnOwner;
	local Projectile Ball;

	PawnOwner = Pawn(Owner);

	AmmoType.UseAmmo(1);

	bPointing = true;
	if (bRapidFire || (FiringSpeed > 0))
		PawnOwner.PlayRecoil(FiringSpeed);
	if (Affector != none)
		Affector.FireEffect();

	// A mid-switch shot (in-flight allowance) must not play fire anims: they
	// hijack DownWeapon's AnimEnd and restart the holster server-side only
	// (the client's ClientDown tween is unaffected by its own shot).
	if (bAlt) {
		if (!bChangeWeapon && !IsInState('DownWeapon'))
			DetPlayServerFireAnim(true);
		Ball = IGPlus_DetFireBall(StepLoc, StepView);
		if (bbPlayer(Owner) != None)
			bbPlayer(Owner).IGPlus_NoteOwnBall(ST_ShockProj(Ball), bbPlayer(Owner).CurrentTimeStamp);
	} else {
		if (!bChangeWeapon && !IsInState('DownWeapon'))
			DetPlayServerFireAnim(false);
		// NextSDOM: traced once the tick's packets are all read, in the order
		// the shots were fired (bbPlayer.IGPlus_QueueShot), as the NextIG rifle.
		if (IGPlus_bNextRifle == false || bbPlayer(PawnOwner) == None
				|| bbPlayer(PawnOwner).IGPlus_QueueShot(self, StepView, StepLoc) == false)
			DeterministicTraceFire(0.0, StepView, StepLoc);
	}
}

// One pass of the fire anim, like ST_ripper.DetPlayFireAnim. The server's weapon
// stays in Idle (AnimEnd off), so the stock looping Fire1/Fire2 never stopped and
// other players saw the shock keep firing after a single shot.
function DetPlayServerFireAnim(bool bAlt) {
	if (bAlt) {
		PlayOwnedSound(AltFireSound, SLOT_None, Pawn(Owner).SoundDampening*4.0);
		PlayAnim('Fire2', 0.4 + 0.4 * FireAdjust, 0.05);
	} else {
		PlayOwnedSound(FireSound, SLOT_None, Pawn(Owner).SoundDampening*4.0);
		PlayAnim('Fire1', 0.30 + 0.30 * FireAdjust, 0.05);
	}
}

// Around a moving lift our ball leaves from where our client's screen has us
// (bbPlayer.IGPlus_OwnLiftLead), like the other projectiles, so the ball that
// hits and blasts is the one on that screen. On the lift it meets that lift
// where the screen has it (IGPlus_LiftShot). Only for a client that draws its
// own ball from its own weapon (Predictive Shock Combos). Else, and when there
// is no room for a ball there, from our own spot as before.
function Projectile IGPlus_DetFireBall(vector StepLoc, rotator StepView) {
	local bbPlayer P;
	local vector Lead;
	local ST_ShockProj Ball;
	local IGPlus_LiftShot LS;

	P = bbPlayer(Owner);
	if (P != None && P.RemoteRole == ROLE_AutonomousProxy && IsPingCompEnabled()
		&& P.IGPlus_PredictiveShockCombos() && P.IGPlus_EnableInputReplication == false)
		Lead = P.IGPlus_OwnLiftLead();
	if (VSize(Lead) > 2.0)
		Ball = ST_ShockProj(DeterministicProjectileFire(AltProjectileClass, StepLoc - Lead, StepView));
	if (Ball == None)
		return DeterministicProjectileFire(AltProjectileClass, StepLoc, StepView);
	Ball.IGPlus_FireLiftLead = vect(0,0,0);
	Ball.IGPlus_bLiftShot = true;
	LS = class'IGPlus_LiftShot'.static.Begin(Ball, P);
	if (LS != None)
		LS.Hold();
	return Ball;
}

function Projectile DeterministicProjectileFire(class<projectile> ProjClass, vector ShotLoc, rotator ShotRot) {
	local vector Start, X, Y, Z;
	local Pawn PawnOwner;

	PawnOwner = Pawn(Owner);
	Owner.MakeNoise(PawnOwner.SoundDampening);

	GetAxes(ShotRot, X, Y, Z);
	Start = ShotLoc + CalcDrawOffset() + FireOffset.X * X + FireOffset.Y * Y + FireOffset.Z * Z;
	AdjustedAim = ShotRot;
	return Spawn(ProjClass, , , Start, AdjustedAim);
}

function PostBeginPlay()
{
	Super.PostBeginPlay();

	ForEach AllActors(Class'IGPlus_WeaponImplementation', WImp)
		break;
}

simulated function yModInit() {
	if (PlayerPawn(Owner) == None)
		return;

	yMod = PlayerPawn(Owner).Handedness;
	if (yMod != 2.0)
		yMod *= Default.FireOffset.Y;
	else
		yMod = 0;

	CDO = CalcDrawOffsetClient();
}

simulated function bool ClientFire(float Value) {
	local Pawn PawnOwner;
	local bbPlayer bbP;
	local TournamentPlayer TP;

	if (!bCanClientFire)
		return false;

	PawnOwner = Pawn(Owner);
	
	if (PawnOwner == None) 
		return false;
	TP = TournamentPlayer(PawnOwner);
	if (bChangeWeapon
		|| (PawnOwner.PendingWeapon != none && PawnOwner.PendingWeapon != self)
		|| (TP != none && TP.ClientPending != none && TP.ClientPending != self))
		return false;

	bbP = bbPlayer(PawnOwner);

	if (IsPingCompEnabled() && Owner.Role == ROLE_AutonomousProxy && bbP != None) {
		if (IsDetActive()) {
			return true;
		}

		if (!Super.ClientFire(Value))
			return false;

		if (IGPlus_ClientBeam(bbP))
			ClientTraceFire();
		return true;
	}
	
	return Super.ClientFire(Value);
}

// Does the shooter's client draw its own beam at the click? A client setting
// here, which the server reads too (SpawnEffect). NextSDOM's rifle always
// does (SDOM_ShockRifle).
simulated function bool IGPlus_ClientBeam(bbPlayer BP) {
	return BP != None && BP.ClientWeaponSettingsData.bShockBeamUseClientSideAnimations;
}

// Client-side shock beam tracing and effect spawning
simulated function ClientTraceFire(
	optional bool bUseShotData,
	optional rotator ShotView,
	optional vector ShotLoc,
	optional bool bToOwnDisc // the beam met our own disc (IGPlus_OwnDiscOnBeam)
) {
    local vector HitLocation, HitNormal, StartTrace, EndTrace, X, Y, Z;
    local actor Other;
    local Pawn PawnOwner;
    local vector SmokeLocation;
	local bbPlayer bbP;
	local rotator AimRot;
	local vector AimLoc;
	local ST_ShockProj Ball;
	local float Reach;

    PawnOwner = Pawn(Owner);
	
    if (PawnOwner == None)
        return;

	bbP = bbPlayer(PawnOwner);

	if (IsPingCompEnabled() == false || IGPlus_ClientBeam(bbP) == false)
     	return;

	yModInit();

	if (bUseShotData) {
		AimRot = ShotView;
		AimLoc = ShotLoc;
	} else {
		AimRot = PawnOwner.ViewRotation;
		AimLoc = Owner.Location;
	}

	GetAxes(AimRot, X, Y, Z);

	StartTrace = AimLoc + CDO + yMod * Y + FireOffset.Z * Z;

	EndTrace = StartTrace + (10000 * X);
	// NextSDOM: the hit line starts at the eye and crosses the whole map, as
	// the NextIG rifle's. The drawn beam still leaves the gun (SmokeLocation).
	if (IGPlus_bNextRifle && bbP != None) {
		StartTrace = AimLoc + bbP.IGPlus_ClientShotEye() * vect(0,0,1);
		EndTrace = StartTrace + IGPLUS_NEXT_BEAM_RANGE * X;
	}
	
	SmokeLocation = AimLoc + CDO + (FireOffset.X + 20) * X + yMod * Y + FireOffset.Z * Z;

	if (Trace(HitLocation, HitNormal, EndTrace, StartTrace, true) != None) {
		Other = Level;
		EndTrace = HitLocation;
	}

	if (Other == None) {
		if (GetWeaponSettings().ShockBeamUseReducedHitbox) {
			Other = WImp.TraceShotClient(HitLocation, HitNormal, EndTrace, StartTrace, PawnOwner);
		} else {
			Other = bbP.TraceShotClient(HitLocation, HitNormal, EndTrace, StartTrace);
		}
	}
	
	if (Other == PawnOwner) {
		Other = None;
		HitLocation = EndTrace;
	}
		
	if (Other == None) {
		HitLocation = EndTrace;
	}

	// Our own disc stops the beam, as on the server.
	if (bToOwnDisc && VSize(IGPlus_OwnDiscBeamEnd - StartTrace) < VSize(HitLocation - StartTrace))
		HitLocation = IGPlus_OwnDiscBeamEnd;

	// Our own ball on the beam (client-side shock balls): the combo is here and
	// now, and the server's ring for it is dropped (IGPlus_OwnerComboRing).
	// Only where the server is sure to agree: a combo shown that didn't happen
	// is worse than one shown a ping late. Never from a lift, where our
	// position and the server's disagree.
	if (Level.NetMode == NM_Client && bbP.ClientWeaponSettingsData.bShockProjectileUseClientSideAnimations
		&& (bbP.IGPlus_PredictiveShockCombos() || bbP.bDrawDebugData)
	) {
		Reach = IGPlus_BeamReach(StartTrace, StartTrace + 10000.0 * X);
		if (bToOwnDisc)
			Reach = FMin(Reach, VSize(IGPlus_OwnDiscBeamEnd - StartTrace));
		IGPlus_DebugBeam("client", StartTrace, X, Reach);
		if (bbP.IGPlus_PredictiveShockCombos()) {
			// A deterministic shot's move carries our verdict to the server.
			if (bUseShotData)
				Ball = IGPlus_ClientOwnBall(bbP, StartTrace, X, Reach);
			else
				Ball = IGPlus_OwnBallNoVerdict(bbP, StartTrace, X, Reach);
			if (bUseShotData && bbP.bDrawDebugData)
				bbP.ClientDebugMessage("Shock beam (client) verdict on our own balls: "$IGPlus_VerdictName(bbP.IGPlus_OwnBallVerdict));
		}
		if (Ball != None) {
			HitLocation = Ball.Location;
			Ball.IGPlus_PredictCombo();
		}
	}

	ClientSpawnBeam(HitLocation, SmokeLocation);
}

// Client: how far our beam goes before something other than our own balls
// stops it, by the server's blocking rules (bbPlayer.TraceShot). A trace that
// stops on our own ball can end short of it, so it must not set the reach.
simulated function float IGPlus_BeamReach(vector Start, vector End) {
	local Actor A;
	local vector HitLoc, HitNorm;

	foreach TraceActors(class'Actor', A, HitLoc, HitNorm, End, Start) {
		if (A == Owner || (ST_ShockProj(A) != None && ST_ShockProj(A).IGPlus_bOwnTimeline))
			continue;
		if (A == Level || Mover(A) != None || A.bProjTarget || (A.bBlockActors && A.bBlockPlayers))
			return VSize(HitLoc - Start);
	}
	return VSize(End - Start);
}

// Debug (enableDebugData): how close this beam passes the shooter's own ball,
// as each side has it (the server where the shooter's screen has it).
simulated function IGPlus_DebugBeam(string Side, vector Start, vector Dir, optional float Reach) {
	local ST_ShockProj P, Best;
	local bbPlayer BP;
	local vector Loc, BestLoc;
	local float D, BestD;
	local bool bFound;
	local string Extra;

	BP = bbPlayer(Owner);
	if (BP == None || BP.bDrawDebugData == false)
		return;
	foreach AllActors(class'ST_ShockProj', P) {
		if (P.Instigator != Owner || P.bDeleteMe)
			continue;
		if (Level.NetMode == NM_Client) {
			if (P.bHidden)
				continue;
			Loc = P.Location;
		} else if (BP.IGPlus_PredictiveShockCombos() == false) {
			Loc = P.Location; // the old client-side animation is tested live
		} else if (P.IGPlus_OwnerSeesBall(BP, Loc) == false) {
			continue;
		}
		D = VSize((Loc - Start) - Dir * ((Loc - Start) dot Dir));
		if (bFound == false || D < BestD) {
			bFound = true;
			BestD = D;
			BestLoc = Loc;
			Best = P;
		}
	}
	if (bFound == false)
		return;
	if (Level.NetMode == NM_Client && BP.IGPlus_PredictiveShockCombos() == false) {
		Extra = ", old client-side animation";
	} else if (Level.NetMode == NM_Client) {
		Extra = ", ball "$int((BestLoc - Start) dot Dir)$"uu out, beam reaches "$int(Reach)$"uu, ";
		if (Best.Physics == PHYS_None)
			Extra = Extra$"ball stopped";
		else if (Best.IGPlus_bFromMover || BP.IGPlus_OnMovingLift())
			Extra = Extra$"lift, server decides";
		else if (Best.IGPlus_bTouched)
			Extra = Extra$"touched something, server decides";
		else if (class'ST_Translocator'.static.IGPlus_RayHitsCylinder(Start, Dir, Reach, BestLoc,
				Best.CollisionRadius - IGPLUS_COMBO_MARGIN, Best.CollisionHeight - IGPLUS_COMBO_MARGIN))
			Extra = Extra$"clear hit";
		else if (class'ST_Translocator'.static.IGPlus_RayHitsCylinder(Start, Dir, Reach, BestLoc, Best.CollisionRadius, Best.CollisionHeight))
			Extra = Extra$"edge hit";
		else
			Extra = Extra$"misses it";
	}
	BP.ClientDebugMessage("Shock beam ("$Side$") from "$class'ST_ShockProj'.static.IGPlus_Vec(Start)
		$", ball at "$class'ST_ShockProj'.static.IGPlus_Vec(BestLoc)$", passes "$int(BestD)$"uu from its centre"$Extra);
}

// Client and server have our ball and beam within 1-2uu of each other
// (measured), so a beam this far inside the ball hits it on the server too.
const IGPLUS_COMBO_MARGIN = 3.0;

// Client: the nearest of our own flying balls the beam passes clearly through
// before MaxDist (IGPlus_BeamReach). Nearer the edge, for a ball fired from
// a lift, or for one that touched something on our screen
// (ST_ShockProj.IGPlus_ClientTouchCheck), the server's combo is shown instead.
simulated function ST_ShockProj IGPlus_OwnBallOnBeam(vector Start, vector Dir, float MaxDist) {
	local ST_ShockProj P, Best;
	local float D, BestD;

	foreach AllActors(class'ST_ShockProj', P) {
		if (P.IGPlus_bOwnTimeline == false || P.bHidden || P.bDeleteMe
			|| P.Physics == PHYS_None || P.Instigator != Owner || P.IGPlus_bFromMover)
			continue;
		P.IGPlus_ClientTouchCheck();
		if (P.IGPlus_bTouched)
			continue;
		if (class'ST_Translocator'.static.IGPlus_RayHitsCylinder(Start, Dir, MaxDist, P.Location,
				P.CollisionRadius - IGPLUS_COMBO_MARGIN, P.CollisionHeight - IGPLUS_COMBO_MARGIN) == false)
			continue;
		D = (P.Location - Start) dot Dir;
		if (Best == None || D < BestD) {
			Best = P;
			BestD = D;
		}
	}
	return Best;
}

// Client: this beam and our own balls, as our screen has them, and the ball
// to draw the combo on. The shot's move carries the verdict to the server
// (bbPlayer.IGPlus_OwnBallVerdict), which follows it where its own record of
// the ball agrees (IGPlus_VerdictBall): both machines then have the same
// combo on the same ball, or none. So any hit on the ball counts here, to its
// edge. No verdict (the server's own trace decides, a combo shows a ping
// late) where our screen can't be trusted: on a moving lift, near a ball we
// can't place, on a ball that touched something on our screen (the server's
// may have exploded there, ST_ShockProj.IGPlus_ClientTouchCheck), or on a
// ball older than our newest two.
simulated function ST_ShockProj IGPlus_ClientOwnBall(bbPlayer BP, vector Start, vector Dir, float MaxDist) {
	local ST_ShockProj P, Best;
	local float D, BestD, Margin;
	local bool bUnsure;
	local int i;

	BP.IGPlus_OwnBallVerdict = 0;
	// Input replication tests our ball live, not on our own timeline.
	if (BP.IGPlus_EnableInputReplication)
		return IGPlus_OwnBallNoVerdict(BP, Start, Dir, MaxDist);
	if (BP.IGPlus_OnMovingLift())
		return None;

	foreach AllActors(class'ST_ShockProj', P) {
		if (P.IGPlus_bOwnTimeline == false || P.bHidden || P.bDeleteMe || P.Physics == PHYS_None || P.Instigator != Owner)
			continue;
		// Its path up to this beam's frame: the beam leaves before the frame
		// moves the ball, and before the ball's own Tick looks.
		P.IGPlus_ClientTouchCheck();
		// Fired from a lift, or its server copy came without ours: the server
		// has it somewhere else. Touched something on our screen: the server
		// has it here, or no more.
		if (P.IGPlus_bFromMover || P.IGPlus_bTouched) {
			Margin = IGPLUS_VERDICT_SLACK;
			if (P.IGPlus_bFromMover)
				Margin = 64.0;
			if (class'ST_Translocator'.static.IGPlus_RayHitsCylinder(Start, Dir, MaxDist, P.Location,
					P.CollisionRadius + Margin, P.CollisionHeight + Margin))
				bUnsure = true;
			continue;
		}
		if (class'ST_Translocator'.static.IGPlus_RayHitsCylinder(Start, Dir, MaxDist, P.Location,
				P.CollisionRadius, P.CollisionHeight) == false)
			continue;
		D = (P.Location - Start) dot Dir;
		if (Best == None || D < BestD) {
			Best = P;
			BestD = D;
		}
	}
	if (bUnsure)
		return None;
	if (Best == None) {
		BP.IGPlus_OwnBallVerdict = 1;
		return None;
	}
	for (i = 0; i < 2; i++)
		if (Best.IGPlus_SpawnTS > 0.0 && Best.IGPlus_SpawnTS == BP.IGPlus_OwnBallTS[i]) {
			BP.IGPlus_OwnBallVerdict = 2 + i;
			return Best;
		}
	return None;
}

static function string IGPlus_VerdictName(int Verdict) {
	switch (Verdict) {
		case 1: return "it met none";
		case 2: return "it set off our newest";
		case 3: return "it set off the one before our newest";
	}
	return "none given, the server decides";
}

// Client: the ball to draw a combo on when the shot carries no verdict: only
// where the server's own trace is sure to agree (IGPlus_OwnBallOnBeam).
simulated function ST_ShockProj IGPlus_OwnBallNoVerdict(bbPlayer BP, vector Start, vector Dir, float MaxDist) {
	local ST_ShockProj Ball;

	if (BP.IGPlus_OnMovingLift())
		return None;
	Ball = IGPlus_OwnBallOnBeam(Start, Dir, MaxDist);
	// A nearer ball of ours on the beam that we wouldn't draw on (the beam
	// only grazes it, or it was fired from a lift) may take the beam on the
	// server, and we would draw a combo on the wrong ball.
	if (Ball != None && IGPlus_OwnBallBlocked(Start, Dir, Ball))
		return None;
	return Ball;
}

// Client: another of our own flying balls is on the beam before Ball. It is
// not one the beam passes clearly through, or IGPlus_OwnBallOnBeam had picked it.
simulated function bool IGPlus_OwnBallBlocked(vector Start, vector Dir, ST_ShockProj Ball) {
	local ST_ShockProj P;
	local float D, BallD;

	BallD = (Ball.Location - Start) dot Dir;
	foreach AllActors(class'ST_ShockProj', P) {
		if (P == Ball || P.IGPlus_bOwnTimeline == false || P.bHidden || P.bDeleteMe
			|| P.Physics == PHYS_None || P.Instigator != Owner)
			continue;
		D = (P.Location - Start) dot Dir;
		if (D < BallD && class'ST_Translocator'.static.IGPlus_RayHitsCylinder(Start, Dir, BallD, P.Location,
				P.CollisionRadius, P.CollisionHeight))
			return true;
	}
	return false;
}

simulated function ClientSpawnBeam(vector HitLocation, vector SmokeLocation) {
	local ShockBeam Smoke;
	local Vector DVector;
	local int NumPoints;
	local rotator SmokeRotation;
	
	DVector = HitLocation - SmokeLocation;
	NumPoints = VSize(DVector)/135.0;
	if (NumPoints < 1) {
		return;
	}
		
	SmokeRotation = rotator(DVector);
	SmokeRotation.roll = Rand(65535);
	
	Smoke = Spawn(class'ShockBeam', Owner,, SmokeLocation, SmokeRotation);

	Smoke.MoveAmount = DVector/NumPoints;
	Smoke.NumPuffs = NumPoints - 1;

	if (bbPlayer(Owner) != None)
		bbPlayer(Owner).xxClientDemoFix(None, class'ShockBeam', SmokeLocation, , , SmokeRotation, , , DVector/NumPoints, NumPoints-1);
}

simulated function bool ClientAltFire(float Value) {
	local Pawn PawnOwner;
	local bbPlayer bbP;
	local TournamentPlayer TP;

	if (!bCanClientFire)
		return false;

	PawnOwner = Pawn(Owner);
	
	if (PawnOwner == None)
		return false;
	TP = TournamentPlayer(PawnOwner);
	if (bChangeWeapon
		|| (PawnOwner.PendingWeapon != none && PawnOwner.PendingWeapon != self)
		|| (TP != none && TP.ClientPending != none && TP.ClientPending != self))
		return false;

	bbP = bbPlayer(PawnOwner);

	if (IsPingCompEnabled() && Owner.Role == ROLE_AutonomousProxy && bbP != None) {
		if (IsDetActive()) {
			return true;
		}

		if (!Super.ClientAltFire(Value))
			return false;

		if (bbP.ClientWeaponSettingsData.bShockProjectileUseClientSideAnimations)
			ClientSpawnAltProjectileEffects();
		return true;
	}
	
	return Super.ClientAltFire(Value); 
}

// Client: where our shot leaves the gun, as the server spawns it.
simulated function vector IGPlus_ShotStart(rotator Aim, vector Loc) {
	local vector X, Y, Z;
	local float Hand;

	Hand = 1.0;
	if (PlayerPawn(Owner) != None)
		Hand = FClamp(PlayerPawn(Owner).Handedness, -1.0, 1.0);
	GetAxes(Aim, X, Y, Z);
	if (bHideWeapon)
		return Loc + CalcDrawOffsetClient() + FireOffset.X * X + FireOffset.Z * Z;
	return Loc + CalcDrawOffsetClient() + FireOffset.X * X + FireOffset.Y * Hand * Y + FireOffset.Z * Z;
}

simulated function ClientSpawnAltProjectileEffects(
	optional bool bUseShotData,
	optional rotator ShotView,
	optional vector ShotLoc
) {
	local Pawn PawnOwner;
	local vector X, Y, Z;
	local vector Start;
	local float Hand;
	local bbPlayer bbP;
	local rotator AimRot;
	local vector AimLoc;

	PawnOwner = Pawn(Owner);

	bbP = bbPlayer(PawnOwner);

	if (Owner.IsA('PlayerPawn'))
		Hand = FClamp(PlayerPawn(Owner).Handedness, -1.0, 1.0);
	else
		Hand = 1.0;

	if (bUseShotData) {
		AimRot = ShotView;
		AimLoc = ShotLoc;
	} else {
		AimRot = PawnOwner.ViewRotation;
		AimLoc = Owner.Location;
	}

	GetAxes(AimRot, X, Y, Z);
	
	if (bHideWeapon)
		Start = AimLoc + CalcDrawOffsetClient() + FireOffset.X * X + FireOffset.Z * Z;
	else
		Start = AimLoc + CalcDrawOffsetClient() + FireOffset.X * X + FireOffset.Y * Hand * Y + FireOffset.Z * Z;

	// Predictive Shock Combos: our ball leaves our own weapon. On a moving lift
	// the server's leaves from further along the lift's path, and the server
	// allows for that when it tests our beam (ST_ShockProj.IGPlus_OwnerSeesBall).
	// The old client-side animation shifts its ball toward the server's.
	if (bbP != None && bbP.IGPlus_PredictiveShockCombos() == false)
		Start.Z += bbP.GetMoverFireZOffset();

	LocalDummy = ST_ShockProj(Spawn(AltProjectileClass,,, Start, AimRot));
	if (LocalDummy != None) {
		LocalDummy.RemoteRole = ROLE_None;
		LocalDummy.Instigator = PawnOwner;
		LocalDummy.LifeSpan = FMax(0.2, PawnOwner.PlayerReplicationInfo.Ping * 0.00125) * Level.TimeDilation;
		LocalDummy.SetCollision(false, false, false);
		if (bbP != None && bbP.IGPlus_PredictiveShockCombos()) {
			// Our own ball until the server's takes over from it (ST_ShockProj):
			// it stops at walls like the server's, nothing else touches it.
			LocalDummy.IGPlus_bLocalBall = true;
			LocalDummy.IGPlus_bOwnTimeline = true;
			LocalDummy.IGPlus_SpawnTS = Level.TimeSeconds;
			LocalDummy.IGPlus_TouchFrom = Start;
			LocalDummy.IGPlus_bFromMover = bbP.IGPlus_OnMovingLift();
		} else {
			LocalDummy.bCollideWorld = false;
		}
		if (bbP != None && bbP.bDrawDebugData)
			bbP.ClientDebugMessage("Shock ball (client) from "$class'ST_ShockProj'.static.IGPlus_Vec(Start)$" aim "$(AimRot.Pitch & 65535)$","$(AimRot.Yaw & 65535));
		if (bbP != None)
			bbP.IGPlus_DemoTrack(LocalDummy);
	}
}

function TraceFire(float Accuracy) {
	local Pawn PawnOwner;

	PawnOwner = Pawn(Owner);
	if (PawnOwner == none)
		return;

	if (Role == ROLE_Authority
		&& Level.NetMode != NM_Client
		&& IsDetActive())
		return;

	TraceFireAt(Accuracy, PawnOwner.ViewRotation, Owner.Location, CalcDrawOffset());
}

function DeterministicTraceFire(float Accuracy, rotator ShotRot, vector ShotLoc) {
	local Pawn PawnOwner;
	local vector DrawOffsetLoc;

	PawnOwner = Pawn(Owner);
	if (PawnOwner == none)
		return;

	DrawOffsetLoc = PawnOwner.BaseEyeHeight * vect(0,0,1) + ((0.01 * PlayerViewOffset) >> ShotRot);
	TraceFireAt(Accuracy, ShotRot, ShotLoc, DrawOffsetLoc);
}

function TraceFireAt(float Accuracy, rotator AimRot, vector AimLoc, vector DrawOffsetLoc) {
	local vector HitLocation, HitNormal, StartTrace, EndTrace, X,Y,Z;
	local actor Other;
	local Pawn PawnOwner;
	local vector SmokeLocation;
	local vector LiftLead;
	local bbPlayer bbP;
	local vector LiftHitLoc, LiftHitNormal;
	local bool bLiftHit;
	local ST_Translocator TL;
	local Actor OwnDisc;
	local ST_ShockProj OwnBall;
	local vector OwnBallLoc;
	local float BeamDist;
	local vector RecHit;

	PawnOwner = Pawn(Owner);
	if (PawnOwner == none)
		return;

	Owner.MakeNoise(PawnOwner.SoundDampening);

	GetAxes(AimRot,X,Y,Z);
	StartTrace = AimLoc + DrawOffsetLoc + FireOffset.Y * Y + FireOffset.Z * Z; 
	SmokeLocation = AimLoc + DrawOffsetLoc + (FireOffset.X + 20) * X + FireOffset.Y * Y + FireOffset.Z * Z;
	// On a moving lift the shooter's screen has the shooter a round trip of
	// lift travel behind here (bbPlayer.IGPlus_OwnLiftLead): the shot leaves
	// from there, as the sniper's does. The drawn beam still leaves the
	// shooter where others see it. The shooter's own lift counts where that
	// screen had it too (bbPlayer.IGPlus_TraceMover), the real one not at all.
	bbP = bbPlayer(PawnOwner);
	// NextSDOM: from the eye, as on the shooter's client (ClientTraceFire),
	// with the eye height its move brought (bbPlayer.IGPlus_ServerShotEye).
	if (IGPlus_bNextRifle && PlayerPawn(Owner) != None) {
		if (bbP != None && IsDetActive())
			StartTrace = AimLoc + bbP.IGPlus_ServerShotEye() * vect(0,0,1);
		else
			StartTrace = AimLoc + PawnOwner.EyeHeight * vect(0,0,1);
	}
	if (IsPingCompEnabled() && bbP != None)
		LiftLead = bbP.IGPlus_OwnLiftLead();
	if (LiftLead != vect(0,0,0))
		StartTrace -= LiftLead;

	EndTrace = StartTrace + (Accuracy * (FRand() - 0.5 )* Y * 1000) + (Accuracy * (FRand() - 0.5 ) * Z * 1000);

	if (bBotSpecialMove && (Tracked != None) && (
			((Owner.Acceleration == vect(0,0,0)) && (VSize(Owner.Velocity) < 40)) ||
			(Normal(Owner.Velocity) Dot Normal(Tracked.Velocity) > 0.95)
		)
	) {
		EndTrace += 10000 * Normal(Tracked.Location - StartTrace);
	} else {
		// Keep bot/legacy auto-aim only when ping comp deterministic view is not in effect.
		if (!(IsPingCompEnabled() && PlayerPawn(Owner) != None))
			AdjustedAim = PawnOwner.AdjustAim(1000000, StartTrace, 2.75*AimError, False, False);
		else
			AdjustedAim = AimRot;
		
		if (IGPlus_bNextRifle)
			EndTrace += IGPLUS_NEXT_BEAM_RANGE * vector(AdjustedAim);
		else
			EndTrace += (10000 * vector(AdjustedAim));
	}

	Tracked = None;
	bBotSpecialMove = false;

	if (LiftLead != vect(0,0,0)) {
		bLiftHit = bbP.IGPlus_TraceMover(bbP.IGPlus_OwnLift(), StartTrace + LiftLead, EndTrace + LiftLead, LiftHitLoc, LiftHitNormal);
		if (bLiftHit) {
			LiftHitLoc -= LiftLead;
			EndTrace = LiftHitLoc;
		}
		bbP.IGPlus_OwnLiftShotShift = LiftLead;
	}
	// Our own balls, as our client's screen had them for this beam
	// (bbPlayer.IGPlus_OwnBallVerdict). A ball it set off that we don't have
	// like that: no verdict, our own trace decides, as before. With a verdict
	// our balls are out of the trace (UTPure.IGPlus_CompOwnBall).
	if (bbP != None && bbP.IGPlus_OwnBallVerdict >= 2) {
		OwnBall = IGPlus_VerdictBall(bbP, StartTrace, Normal(EndTrace - StartTrace), OwnBallLoc);
		if (OwnBall == None)
			bbP.IGPlus_OwnBallVerdict = 0;
	}
	if (WImp.WeaponSettings.ShockBeamUseReducedHitbox)
		Other = WImp.TraceShot(HitLocation, HitNormal, EndTrace, StartTrace, PawnOwner);
	else
		Other = PawnOwner.TraceShot(HitLocation,HitNormal,EndTrace,StartTrace);
	if (bbP != None)
		bbP.IGPlus_OwnBallVerdict = 0; // about this beam's trace only
	if (LiftLead != vect(0,0,0)) {
		bbP.IGPlus_OwnLiftShotShift = vect(0,0,0);
		if (bLiftHit && Other == None) {
			Other = bbP.IGPlus_OwnLift();
			HitLocation = LiftHitLoc;
			HitNormal = LiftHitNormal;
		}
	}

	// Our own deterministic disc: as our screen had it (ST_Translocator.IGPlus_DetOwnBeam).
	if (bbP != None && bbP.IGPlus_DetOwnBeamMode != 0) {
		TL = ST_Translocator(PawnOwner.FindInventoryType(class'ST_Translocator'));
		if (TL != None) {
			OwnDisc = TL.IGPlus_DetOwnBeam(bbP, Other, StartTrace, HitLocation, vector(AdjustedAim));
			if (OwnDisc != Other) {
				Other = OwnDisc;
				HitNormal = -vector(AdjustedAim);
			}
		}
		// The verdict is about this beam only: a combo it sets off must
		// still find the disc (its rewind places the disc the same way).
		bbP.IGPlus_DetOwnBeamMode = 0;
	}

	// The ball our client set off, if the beam gets that far here too: the
	// combo, where our screen had the ball.
	if (OwnBall != None) {
		BeamDist = 10000.0;
		if (Other != None)
			BeamDist = VSize(HitLocation - StartTrace);
		if (class'ST_Translocator'.static.IGPlus_RayHitsCylinder(StartTrace, Normal(EndTrace - StartTrace), BeamDist, OwnBallLoc,
				OwnBall.CollisionRadius + IGPLUS_VERDICT_SLACK, OwnBall.CollisionHeight + IGPLUS_VERDICT_SLACK)) {
			Other = OwnBall;
			HitLocation = OwnBallLoc;
			HitNormal = -Normal(EndTrace - StartTrace);
		} else if (bbP.bDrawDebugData) {
			bbP.ClientDebugMessage("Shock combo (server): our client drew one, not made: the beam is stopped "$int(BeamDist)$"uu out here, before the ball");
		}
	}

	// Against the shooter's own trace, before the damage, as the NextIG
	// rifle's. A miss ends where the beam ends.
	if (IGPlus_bNextRifle && bbP != None && IsDetActive()) {
		RecHit = HitLocation;
		if (Other == None)
			RecHit = EndTrace;
		bbP.IGPlus_SDNoteShot(Other, false, StartTrace, AdjustedAim, RecHit, 0);
		bbP.IGPlus_HitCompare(Other, false, StartTrace, vector(AdjustedAim), RecHit);
	}

	PendingSmokeLocation = SmokeLocation;
	IGPlus_DebugBeam("server", StartTrace, Normal(EndTrace - StartTrace));
	ProcessTraceHit(Other, HitLocation, HitNormal, vector(AdjustedAim), Y, Z);
}

// The two machines have our ball and beam a unit or two apart (measured), so
// a hit on our client is a hit here within this much.
// 4uu of slack around the ball, so a cheat gains 4uu on its own ball only
const IGPLUS_VERDICT_SLACK = 4.0;

// Server: the ball our client says this beam set off (bbPlayer.IGPlus_OwnBallVerdict:
// 2 our newest, 3 the one before), if we have it like that: still there,
// flying on our client's screen at this move (IGPlus_OwnerSeesBall, Loc), and
// on this beam within IGPLUS_VERDICT_SLACK. None: our client drew a combo
// that we can't make.
function ST_ShockProj IGPlus_VerdictBall(bbPlayer P, vector Start, vector Dir, out vector Loc) {
	local ST_ShockProj B;
	local string Why;

	B = P.IGPlus_OwnBalls[P.IGPlus_OwnBallVerdict - 2];
	if (B == None || B.bDeleteMe || (B.IGPlus_bTouchHold && B.IGPlus_OwnerSeesBall(P, Loc) == false)) {
		// Gone, or it waits on something it touched before this beam left.
		if (P.bDrawDebugData)
			Why = P.IGPlus_OwnBallGoneText(P.IGPlus_OwnBallVerdict - 2);
	} else if (B.IGPlus_OwnerSeesBall(P, Loc) == false)
		Why = "the ball had stopped by then";
	else if (class'ST_Translocator'.static.IGPlus_RayHitsCylinder(Start, Dir, 10000.0, Loc,
			B.CollisionRadius + IGPLUS_VERDICT_SLACK, B.CollisionHeight + IGPLUS_VERDICT_SLACK) == false)
		Why = "the beam passes "$int(VSize((Loc - Start) - Dir * ((Loc - Start) dot Dir)))$"uu from the ball's centre here";
	else
		return B;
	if (P.bDrawDebugData)
		P.ClientDebugMessage("Shock combo (server): our client drew one, not made: "$Why);
	return None;
}

function ProcessTraceHit(Actor Other, Vector HitLocation, Vector HitNormal, Vector X, Vector Y, Vector Z)
{
	local PlayerPawn PlayerOwner;
	local Pawn PawnOwner;
	local ST_ProjectileDummy Dummy;
	local ST_ShockProj Proj;
	local bbPlayer bbP;

	PawnOwner = Pawn(Owner);

	bbP = bbPlayer(PawnOwner);

	if (Other==None)
	{
		HitNormal = -X;
		HitLocation = Owner.Location + X*10000.0;
	}

	PlayerOwner = PlayerPawn(Owner);

	if (PlayerOwner != None)
		PlayerOwner.ClientInstantFlash(-0.4, vect(450, 190, 650));
		
	if (PendingSmokeLocation == vect(0,0,0))
		PendingSmokeLocation = Owner.Location + CalcDrawOffset() + (FireOffset.X + 20) * X + FireOffset.Y * Y + FireOffset.Z * Z;

	// Server-side beam spawning
	SpawnEffect(HitLocation, PendingSmokeLocation);
	PendingSmokeLocation = vect(0,0,0);

	if (IsPingCompEnabled() && bbP != None && bbP.ClientWeaponSettingsData.bShockProjectileUseClientSideAnimations == false) {
		Dummy = ST_ProjectileDummy(Other);
	}

	if (Dummy != none)
		Proj = ST_ShockProj(Dummy.Actual);
	else
		Proj = ST_ShockProj(Other);
	
	if (Proj != None)
	{ 
		AmmoType.UseAmmo(2);
		Proj.IGPlus_ComboBy = PawnOwner;
		Proj.SuperExplosion();
		return;
	}
	else
		IGPlus_ServerRing(HitLocation, HitNormal);

	if ((Other != self) && (Other != Owner) && (Other != None)) 
	{
		Other.TakeDamage(
			WImp.WeaponSettings.ShockBeamDamage,
			PawnOwner,
			HitLocation,
			WImp.WeaponSettings.ShockBeamMomentum*60000.0*X,
			MyDamageType);
	}
}

// The beam's ring where it ended, for everyone. NextSDOM's rifle draws the
// shooter's own (SDOM_ShockRifle).
function IGPlus_ServerRing(vector HitLocation, vector HitNormal) {
	Spawn(class'ut_RingExplosion5',,, HitLocation+HitNormal*8,rotator(HitNormal));
}

function SpawnEffect(vector HitLocation, vector SmokeLocation)
{
	local ST_ShockBeamOwnerHidden ServerBeamHidden;
	local ShockBeam ServerBeamVisible;
	local Vector DVector;
	local int NumPoints;
	local rotator SmokeRotation;
	local bbPlayer bbP;

	DVector = HitLocation - SmokeLocation;
	NumPoints = VSize(DVector)/135.0;
	if (NumPoints < 1) {
		return;
	}
		
	SmokeRotation = rotator(DVector);
	SmokeRotation.roll = Rand(65535);

	bbP = bbPlayer(Owner);

	if (IsPingCompEnabled() && IGPlus_ClientBeam(bbP)) {

		ServerBeamHidden = Spawn(class'ST_ShockBeamOwnerHidden', Owner,, SmokeLocation, SmokeRotation);
		ServerBeamHidden.bOwnerNoSee = true;
		ServerBeamHidden.bAlreadyHidden = false;

		ServerBeamHidden.MoveAmount = DVector/NumPoints;
		ServerBeamHidden.NumPuffs = NumPoints - 1;
		// Sent to whoever gets the shooter (bPlayersAlwaysRelevant), not only to
		// those who can see the gun: a beam fired from behind a corner stays visible.
		ServerBeamHidden.bAlwaysRelevant = Owner.bAlwaysRelevant;

	} else {
		
		ServerBeamVisible = Spawn(class'ShockBeam',, , SmokeLocation, SmokeRotation);
		ServerBeamVisible.MoveAmount = DVector/NumPoints;
		ServerBeamVisible.NumPuffs = NumPoints - 1;
		ServerBeamVisible.bAlwaysRelevant = Owner.bAlwaysRelevant;
	}
}

function SetSwitchPriority(pawn Other)
{	// Make sure "old" priorities are kept.
	local int i;
	local name temp, carried;

	if ( PlayerPawn(Other) != None )
	{
		for ( i=0; i<ArrayCount(PlayerPawn(Other).WeaponPriority); i++)
			if ( IsA(PlayerPawn(Other).WeaponPriority[i]) )		// <- The fix...
			{
				AutoSwitchPriority = i;
				return;
			}
		// else, register this weapon
		carried = 'ShockRifle';
		for ( i=AutoSwitchPriority; i<ArrayCount(PlayerPawn(Other).WeaponPriority); i++ )
		{
			if ( PlayerPawn(Other).WeaponPriority[i] == '' )
			{
				PlayerPawn(Other).WeaponPriority[i] = carried;
				return;
			}
			else if ( i<ArrayCount(PlayerPawn(Other).WeaponPriority)-1 )
			{
				temp = PlayerPawn(Other).WeaponPriority[i];
				PlayerPawn(Other).WeaponPriority[i] = carried;
				carried = temp;
			}
		}
	}		
}

function Finish()
{
	if (IsDetActive())
	{
		if (!bChangeWeapon && AmmoType != None && AmmoType.AmmoAmount <= 0)
			bbPlayer(Owner).IGPlus_DetHandleOutOfAmmo(self);
		if (bChangeWeapon)
			GotoState('DownWeapon');
		else
			GotoState('Idle');
		return;
	}
	Super.Finish();
}

function bool PutDown()
{
	local bbPlayer BP;

	BP = bbPlayer(Owner);
	if (BP != none)
		BP.IGPlus_MarkDeterministicSwitchGuard();

	bCanClientFire = false;
	return Super.PutDown();
}

simulated function PlaySelect() {
	bForceFire = false;
	bForceAltFire = false;
	bCanClientFire = false;

	if ( !IsAnimating() || (AnimSequence != 'Select') )
		// Just joined: the weapon settings may not be here yet. A speed read
		// from none is 0, the animation never ends and the weapon never fires.
		if (GetWeaponSettings() != None)
			PlayAnim('Select', GetWeaponSettings().ShockSelectAnimSpeed(), 0.0);
		else
			PlayAnim('Select', 1.0, 0.0);
	Owner.PlaySound(SelectSound, SLOT_Misc, Pawn(Owner).SoundDampening);	
}

simulated function TweenDown() {
	local float TweenTime;

	TweenTime = 0.05;
	bCanClientFire = false;

	if (Owner != none && Owner.IsA('bbPlayer') && bbPlayer(Owner).IGPlus_UseFastWeaponSwitch)
		TweenTime = 0.00;

	if ( IsAnimating() && (AnimSequence != '') && (GetAnimGroup(AnimSequence) == 'Select') )
		TweenAnim( AnimSequence, AnimFrame * GetWeaponSettings().ShockDownTime );
	else
		PlayAnim('Down', GetWeaponSettings().ShockDownAnimSpeed(), TweenTime);
}

simulated function PlayFiring()
{
	PlayOwnedSound(FireSound, SLOT_None, Pawn(Owner).SoundDampening*4.0);
	LoopAnim('Fire1', 0.30 + 0.30 * FireAdjust, 0.05);
}

simulated function PlayAltFiring()
{
	PlayOwnedSound(AltFireSound, SLOT_None, Pawn(Owner).SoundDampening*4.0);
	LoopAnim('Fire2', 0.4 + 0.4 * FireAdjust, 0.05);
}

// Bounce pending switches to DownWeapon before the inherited Idle label
// clobbers a manual weapon choice.
state Idle
{
	function BeginState()
	{
		if ( bChangeWeapon || (Pawn(Owner) != None && Pawn(Owner).PendingWeapon != None && Pawn(Owner).PendingWeapon != self) )
		{
			GotoState('DownWeapon');
			return;
		}
		Super.BeginState();
	}
}

state ClientActive {
	simulated function AnimEnd() {
		// PlaySelect clears this locally. The server's replicated true may
		// already have arrived, so selection must restore readiness locally.
		bCanClientFire = true;
		// Det shots come from the per-move step, not this state. Leave once
		// up, or a select-time click (bForceFire) parks the weapon here and
		// every Fire1 loop re-enters the always-true Det ClientFire.
		if (bWeaponUp && IsDetActive() && Owner != none
			&& (TournamentPlayer(Owner) == none || TournamentPlayer(Owner).ClientPending == none)) {
			PlayIdleAnim();
			GotoState('');
			return;
		}
		Super.AnimEnd();
	}
}

state ClientFiring {

	simulated function bool ClientFire(float Value) {
		return false;
	}

	simulated function bool ClientAltFire(float Value) {
		return false;
	}

	simulated function AnimEnd()
	{
		if (IsDetActive()) {
			PlayIdleAnim();
			GotoState('');
			return;
		}

		if ( (Pawn(Owner) == None) || ((AmmoType != None) && (AmmoType.AmmoAmount <= 0)) )
		{
			PlayIdleAnim();
			GotoState('');
		}
		else if ( !bCanClientFire )
			GotoState('');
		else if ( Pawn(Owner).bFire != 0 )
			Global.ClientFire(0);
		else if ( Pawn(Owner).bAltFire != 0 )
			Global.ClientAltFire(0);
		else
		{
			PlayIdleAnim();
			GotoState('');
		}
	}
}

state ClientAltFiring {
	simulated function bool ClientFire(float Value) {
		return false;
	}

	simulated function bool ClientAltFire(float Value) {
		return false;
	}

	simulated function AnimEnd()
    {
		if (IsDetActive()) {
			PlayIdleAnim();
			GotoState('');
			return;
		}

        if ( (Pawn(Owner) == None) || ((AmmoType != None) && (AmmoType.AmmoAmount <= 0)) )
        {
            PlayIdleAnim();
            GotoState('');
        }
        else if ( !bCanClientFire )
            GotoState('');
        else if ( Pawn(Owner).bFire != 0 )
            Global.ClientFire(0);
        else if ( Pawn(Owner).bAltFire != 0 )
            Global.ClientAltFire(0);
        else
        {
            PlayIdleAnim();
            GotoState('');
        }
    }
}

simulated function vector CalcDrawOffsetClient() {
	local vector DrawOffset;
	local Pawn PawnOwner;
	local vector WeaponBob;
	
	PawnOwner = Pawn(Owner);
	if (PawnOwner == None)
		return vect(0,0,0);

	DrawOffset = CalcDrawOffset();
	
	// On client, make adjustments to match server
	if (Level.NetMode == NM_Client) {
		// Correct for EyeHeight differences
		DrawOffset -= (PawnOwner.EyeHeight * vect(0,0,1));
		DrawOffset += (PawnOwner.BaseEyeHeight * vect(0,0,1));
	
		// Remove WeaponBob, not applied on server
		WeaponBob = BobDamping * PawnOwner.WalkBob;
		WeaponBob.Z = (0.45 + 0.55 * BobDamping) * PawnOwner.WalkBob.Z;
		DrawOffset -= WeaponBob;
	}
	
	return DrawOffset;
}

function Fire(float Value)
{
	if (IsDetActive() && Role == ROLE_Authority && Level.NetMode != NM_Client)
		return;
	Super.Fire(Value);
}

function AltFire(float Value)
{
	if (IsDetActive() && Role == ROLE_Authority && Level.NetMode != NM_Client)
		return;
	Super.AltFire(Value);
}

defaultproperties {
	AltProjectileClass=Class'ST_ShockProj'
}
