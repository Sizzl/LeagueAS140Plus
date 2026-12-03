class IGPlus_WeaponImplementationBase extends IGPlus_WeaponImplementation;

var ST_HitTestHelper CollChecker;
var ST_HitTestHelper HitTestHelper;

// Shock combo explosion tracking for translocator simulation
struct RecentExplosion {
    var vector Location;
    var float TimeStamp;
    var float Radius;
    var float Damage;
    var float Momentum;
    var Pawn Instigator;
};
var RecentExplosion RecentExplosions[16];
var int ExplosionWriteIndex;

var float CachedTickRate;

// Tick Interpolation: how far behind their newest update the shooter's screen
// drew the player they aimed at, as their last move said
// (bbPlayer.IGPlus_PRTNoteInterp). A new projectile of theirs is moved ahead
// by this on top of the one-way ping:
// the shooter led a target that was drawn that much in the past (rig, Nov 14
// 2026: without it the drawn target was 17 units behind the server's when a
// rocket passed it, against 7 with players carried forward as before).
function float IGPlus_GetTickInterpDelayMs(Pawn Instigator) {
	local bbPlayer bbP;

	bbP = bbPlayer(Instigator);
	if (bbP == None || bbP.IGPlus_EnableTickInterp == false || bbP.IGPlus_bPRTInterp == false)
		return 0.0;
	return FMax(0.0, bbP.IGPlus_PRTInterpDelayMs);
}

function float IGPlus_GetLatencyMs(Pawn Instigator, optional bool bOneWay) {
	local bbPlayer bbP;
	local float PingMs;

	if (Instigator == None)
		return 0.0;

	bbP = bbPlayer(Instigator);
	if (bbP != None) {
		if (bbP.PingAverage > 0)
			PingMs = float(bbP.PingAverage);
		if (PingMs <= 0.0 && bbP.PlayerReplicationInfo != None && bbP.PlayerReplicationInfo.Ping > 0)
			PingMs = float(bbP.PlayerReplicationInfo.Ping);
	}

	if (PingMs <= 0.0 && Instigator.PlayerReplicationInfo != None && Instigator.PlayerReplicationInfo.Ping > 0)
		PingMs = float(Instigator.PlayerReplicationInfo.Ping);

	// One way: half the ping holds half the Adaptive Buffering delay (the
	// client's ping runs to the acknowledgement, sent when the move runs).
	// The whole delay lies on the way here, so add the other half.
	if (bOneWay) {
		if (bbP != None)
			PingMs += float(bbP.IGPlus_ABDelayMs);
		return FMax(0.0, 0.5 * PingMs);
	}
	return FMax(0.0, PingMs);
}

function float IGPlus_GetOneWayLatencyMs(Pawn Instigator) {
	return IGPlus_GetLatencyMs(Instigator, true);
}

function float IGPlus_GetHitscanRewindMs(Pawn Instigator) {
	local bbPlayer bbP;

	// Precise Rewind Time: the shooter's report of what the screen showed.
	bbP = bbPlayer(Instigator);
	if (bbP != None && bbP.IGPlus_PRTUsable())
		return bbP.IGPlus_PRTLagMs;
	// No report we can take: our own measure of the shooter's ping, the
	// lowest of the last readings, plus the delays that come on top of it
	// (Adaptive Buffering, Tick Interpolation's drawing delay). The average
	// below comes from the time stamps of the client's moves, which the
	// client writes itself and which run late after every moment of lag.
	if (bbP != None && bbP.IGPlus_PingLowMs() > 0.0
		&& bbP.GetWeaponSettings() != None && bbP.GetWeaponSettings().bEnablePingCompensation)
		return IGPlus_GetServerPingRewindMs(bbP);
	return IGPlus_GetAveragePingRewindMs(Instigator);
}

function float IGPlus_GetServerPingRewindMs(bbPlayer bbP) {
	local float Ms;

	// The cap holds the ping; the two delays go on top (bbPlayer.IGPlus_RewindExtraMs).
	Ms = bbP.IGPlus_PingLowMs();
	if (WSettingsRepl != None && Ms > WSettingsRepl.PingCompensationMax)
		Ms = WSettingsRepl.PingCompensationMax;
	return FMax(0.0, Ms + bbP.IGPlus_RewindExtraMs(1.0));
}

function float IGPlus_GetAveragePingRewindMs(Pawn Instigator) {
	local bbPlayer bbP;
	local float EffectivePing;

	if (Instigator == None)
		return 0.0;

	bbP = bbPlayer(Instigator);
	if (bbP == None) {
		return IGPlus_GetLatencyMs(Instigator, false);
	}

	EffectivePing = IGPlus_GetLatencyMs(Instigator, false);

	if (WSettingsRepl != None && EffectivePing > WSettingsRepl.PingCompensationMax)
		EffectivePing = WSettingsRepl.PingCompensationMax;
	// (A shot whose report failed its check, with Tick Interpolation on: the
	// drawing delay goes on top of the cap, bbPlayer.IGPlus_RewindExtraMs.)
	EffectivePing += bbP.IGPlus_RewindExtraMs(0.0);
	if (EffectivePing < 0.0)
		EffectivePing = 0.0;

	return EffectivePing;
}

function PostBeginPlay() {
	super.PostBeginPlay();

	HitTestHelper = Spawn(class'ST_HitTestHelper');
	CollChecker = Spawn(class'ST_HitTestHelper');
	CollChecker.SetCollision(true, false, false);

	if (Level.NetMode == NM_DedicatedServer)
		CachedTickRate = float(int(ConsoleCommand("get ini:Engine.Engine.NetworkDevice NetServerMaxTickRate")));
	else
		CachedTickRate = 120.0;

	if (CachedTickRate <= 0.0)
		CachedTickRate = 30.0;
}

// Register a shock combo explosion for translocator simulation tracking
function RegisterExplosion(vector ExpLocation, float ExpRadius, float ExpDamage, float ExpMomentum, Pawn ExpInstigator) {
    RecentExplosions[ExplosionWriteIndex].Location = ExpLocation;
    RecentExplosions[ExplosionWriteIndex].TimeStamp = Level.TimeSeconds;
    RecentExplosions[ExplosionWriteIndex].Radius = ExpRadius;
    RecentExplosions[ExplosionWriteIndex].Damage = ExpDamage;
    RecentExplosions[ExplosionWriteIndex].Momentum = ExpMomentum;
    RecentExplosions[ExplosionWriteIndex].Instigator = ExpInstigator;

    ExplosionWriteIndex = (ExplosionWriteIndex + 1) % 16;
}

// Check if a location is within any recent explosion radius
// MaxAge is how far back in time to check (in seconds)
function bool CheckRecentExplosions(ST_TranslocatorTarget TTarget, float MaxAge) {
    local int i;
    local float Age;
    local vector Delta;
    local float Dist;
    local vector MomentumDir;

    if (TTarget == None || TTarget.bDeleteMe)
        return true;

    for (i = 0; i < 16; i++) {
        // Skip empty or old entries
        if (RecentExplosions[i].TimeStamp <= 0)
            continue;

        Age = Level.TimeSeconds - RecentExplosions[i].TimeStamp;
        if (Age > MaxAge)
            continue;

        // Skip explosions from the same player
        if (RecentExplosions[i].Instigator == TTarget.Instigator)
            continue;

        // Check distance to explosion
        Delta = TTarget.Location - RecentExplosions[i].Location;
        Dist = VSize(Delta);

        if (Dist <= RecentExplosions[i].Radius) {
            // Apply damage scaled by distance (like HurtRadius)
            MomentumDir = Normal(Delta);
            TTarget.TakeDamage(
                RecentExplosions[i].Damage * (1.0 - Dist / RecentExplosions[i].Radius),
                RecentExplosions[i].Instigator,
                TTarget.Location,
                MomentumDir * RecentExplosions[i].Momentum * (1.0 - Dist / RecentExplosions[i].Radius),
                'jolted'
            );

            if (TTarget == None || TTarget.bDeleteMe)
                return true;
        }
    }

    return false;
}

function EnhancedHurtRadius(
	Actor  Source,
	float  DamageAmount,
	float  DamageRadius,
	name   DamageName,
	float  Momentum,
	vector HitLocation,
	optional bool bIsRazor2Alt,
	optional float SelfDamageAmount,
	optional float SelfMomentum
) {
	local actor Victim;
	local float damageScale, dist;
	local float DamageDiffraction;
	local float EffectiveRadius;
	local float MomentumScale;
	local vector MomentumDelta, MomentumDir;
	local vector Delta, DeltaXY;
	local vector Closest;
	local vector dir;
	local float ActualDamage, ActualMomentum;
	local bool bIsInstigator;

	local vector SourceGeoLocation, SourceGeoNormal;
	local vector VictimGeoLocation, VictimGeoNormal;
	local vector SightOrigin;

	local UTPure PureRef;
	local bbPlayer bbP;

	bbP = bbPlayer(Source.Instigator);
	
	if (bbP != None)
		PureRef = bbP.zzUTPure;

	if (Source.bHurtEntry)
		return;

	Source.bHurtEntry = true;

	if (CollChecker == none || CollChecker.bDeleteMe) {
		CollChecker = Spawn(class'ST_HitTestHelper',self, , Source.Location);
	}

	CollChecker.SetCollision(true, false, false);
	CollChecker.SetCollisionSize(DamageRadius, DamageRadius);
	CollChecker.SetLocation(HitLocation);

	// A blast on a wall or floor sits on its surface. On stairs the edge of
	// the step it hit is just above it and hides everyone further up. Players
	// in sight of the spot 16 uu above the blast count as in sight too, when
	// that spot is open. Straight up, not out from the wall: out from the wall
	// it would see around the end of a wall. The shooter's client does the
	// same for its own push (bbPlayer.IGPlus_SKSplash).
	SightOrigin = Source.Location;
	if (FastTrace(Source.Location + vect(0,0,16), Source.Location))
		SightOrigin = Source.Location + vect(0,0,16);

	foreach Source.VisibleCollidingActors(class'Actor', Victim, DamageRadius, HitLocation, , true) {
		if (Victim.IsA('Brush') == false)
			continue;

		dir = Victim.Location - HitLocation;
		dist = FMax(1,VSize(dir));
		dir = dir / dist; 
		damageScale = 1 - FMax(0, (dist - Victim.CollisionRadius) / DamageRadius);
		Victim.TakeDamage(
			damageScale * DamageAmount,
			Source.Instigator, 
			Victim.Location - 0.5 * (Victim.CollisionHeight + Victim.CollisionRadius) * dir,
			(damageScale * Momentum * dir),
			DamageName
		);
	}

	foreach CollChecker.TouchingActors(class'Actor', Victim) {
		// A touch lasts while the cylinders overlap, also once the actor's
		// collision is off (a player swapped for their rewound copy, a
		// stand-in after its rewind). Hitting those too could damage a
		// player twice. Only what collides, like stock HurtRadius.
		if (Victim == Source || !Victim.bCollideActors)
			continue;

		bIsInstigator = (Victim == Source.Instigator);

		if (Victim.IsA('StationaryPawn') && WeaponSettings.bEnhancedSplashIgnoreStationaryPawns) {
			// Revert to legacy handling
			dir = Victim.Location - HitLocation;
			dist = FMax(1,VSize(dir));
			dir = dir/dist; 
			damageScale = 1 - FMax(0,(dist - Victim.CollisionRadius)/DamageRadius);
		} else {
			Delta = Victim.Location - HitLocation;
			DeltaXY = Delta * vect(1.0, 1.0, 0.0);
			dist = VSize(Delta);
			dir = Normal(Delta);

			if (Abs(Delta.Z) <= Victim.CollisionHeight) {
				Closest = HitLocation + Normal(DeltaXY) * (VSize(DeltaXY) - Victim.CollisionRadius);
			} else if (VSize(DeltaXY) <= Victim.CollisionRadius) {
				if (Delta.Z > 0.0)
					Closest = HitLocation + FMax(Delta.Z - Victim.CollisionHeight, 0.0) * vect(0.0, 0.0, 1.0);
				else
					Closest = HitLocation + FMin(Delta.Z + Victim.CollisionHeight, 0.0) * vect(0.0, 0.0, 1.0);
			} else {
				// Closest point must be on the cylinder rims, find out where
				Closest = Victim.Location + dir * (Source.CollisionRadius / VSize(dir * vect(1.0, 1.0, 0.0)));
				if (Delta.Z > 0.0)
					Closest.Z = Victim.Location.Z - Victim.CollisionHeight;
				else
					Closest.Z = Victim.Location.Z + Victim.CollisionHeight;
			}

			Delta = Closest - HitLocation;
			if (VSize(Delta) > CollChecker.CollisionRadius)
				continue;

			dist = VSize(Delta);
			dir = Normal(Delta);
			EffectiveRadius = DamageRadius;
			DamageDiffraction = 0.0;

			if (FastTrace(Victim.Location, Source.Location) == false &&
				(SightOrigin == Source.Location || FastTrace(Victim.Location, SightOrigin) == false)
			) {
				EffectiveRadius = DamageRadius * WeaponSettings.SplashWraparoundRadiusScale;
				if (EffectiveRadius <= 0.0 || dist > EffectiveRadius)
					continue;

				if (PureRef != None && PureRef.bCompensationIsActive)
				{	
					// Only UTPlusDummy gets a second chance trace
                    if (Victim.IsA('UTPlusDummy') == false)
                        continue;
                }
				else
                {
                    // Only actual Pawns get a second chance trace.
                    if (Victim.IsA('Pawn') == false)
                        continue;
                }

				// give Pawns a second chance to be hit
				if (HitTestHelper == none || HitTestHelper.bDeleteMe)
					HitTestHelper = Spawn(class'ST_HitTestHelper', self, , Source.Location);
				
				HitTestHelper.bCollideWorld = true;
				HitTestHelper.SetLocation(Source.Location);

				HitTestHelper.FlyTowards(Victim.Location, DamageRadius);
				if (FastTrace(Victim.Location, HitTestHelper.Location) == false)
					continue;

				Trace(SourceGeoLocation, SourceGeoNormal, Closest, HitLocation, false);
				Trace(VictimGeoLocation, VictimGeoNormal, HitLocation, Closest, false);

				DamageDiffraction =
					FClamp(WeaponSettings.SplashMaxDiffraction, 0.0, 1.0) *
					FClamp((VSize(VictimGeoLocation - SourceGeoLocation) - WeaponSettings.SplashMinDiffractionDistance) / dist, 0.0, 1.0);
			}

			MomentumDelta = Victim.Location - HitLocation;
			MomentumDir = Normal(MomentumDelta);

			if (bIsRazor2Alt)
				MomentumDir.Z = FMin(0.45, MomentumDir.Z);

			// Push falls off from the center like stock HurtRadius. Damage to others falls off
			// from the nearest point (a floor blast hurts from the feet). Own damage uses the
			// push scale, so a rocket jump costs stock health.
			MomentumScale = FClamp(1.0 - (VSize(MomentumDelta) - Victim.CollisionRadius)/EffectiveRadius, 0.0, 1.0);
			MomentumScale *= (1.0 - DamageDiffraction);
			if (bIsInstigator)
				damageScale = MomentumScale;
			else
				damageScale = FMin(1.0 - dist/EffectiveRadius, 1.0) * (1.0 - DamageDiffraction);
		}
		
		if (damageScale <= 0.0)
			continue;

		if (bIsInstigator && SelfDamageAmount > 0) {
			ActualDamage = SelfDamageAmount;
			ActualMomentum = SelfMomentum;
		} else {
			ActualDamage = DamageAmount;
			ActualMomentum = Momentum;
		}

		Victim.TakeDamage(
			damageScale * ActualDamage,
			Source.Instigator,
			Victim.Location - 0.5 * (Victim.CollisionRadius + Victim.CollisionHeight) * dir,
			(MomentumScale * ActualMomentum * MomentumDir),
			DamageName
		);
	}

	CollChecker.SetCollision(false, false, false);

	Source.bHurtEntry = false;
}

function SplashDamageWithSelfDamage(
	Actor Source,
	float DamageAmount,
	float SelfDamageAmount,
	float DamageRadius,
	name DamageName,
	float Momentum,
	float SelfMomentum,
	vector HitLocation,
	optional bool bUseEnhancedSplash
) {
	if (bUseEnhancedSplash) {
		EnhancedHurtRadius(Source, DamageAmount, DamageRadius, DamageName, Momentum, HitLocation, false, SelfDamageAmount, SelfMomentum);
	} else {
		HurtRadiusWithSelfDamage(Source, DamageAmount, SelfDamageAmount, DamageRadius, DamageName, Momentum, SelfMomentum, HitLocation);
	}
}

function HurtRadiusWithSelfDamage(
	Actor Source,
	float DamageAmount,
	float SelfDamageAmount,
	float DamageRadius,
	name DamageName,
	float Momentum,
	float SelfMomentum,
	vector HitLocation
) {
	local Actor Victim;
	local float damageScale, dist;
	local vector dir;
	local float ActualDamage, ActualMomentum;
	local bool bIsInstigator;

	if (Source.bHurtEntry)
		return;

	Source.bHurtEntry = true;

	foreach Source.VisibleCollidingActors(class'Actor', Victim, DamageRadius, HitLocation) {
		if (Victim == Source)
			continue;

		bIsInstigator = (Victim == Source.Instigator);

		dir = Victim.Location - HitLocation;
		dist = FMax(1, VSize(dir));
		dir = dir / dist;
		damageScale = 1.0 - FMax(0, (dist - Victim.CollisionRadius) / DamageRadius);

		if (damageScale <= 0.0)
			continue;

		if (bIsInstigator) {
			ActualDamage = SelfDamageAmount;
			ActualMomentum = SelfMomentum;
		} else {
			ActualDamage = DamageAmount;
			ActualMomentum = Momentum;
		}

		Victim.TakeDamage(
			damageScale * ActualDamage,
			Source.Instigator,
			Victim.Location - 0.5 * (Victim.CollisionHeight + Victim.CollisionRadius) * dir,
			damageScale * ActualMomentum * dir,
			DamageName
		);
	}

	Source.bHurtEntry = false;
}

final simulated function float CalcDuckFraction(float CurrentEyeHeight, float DefaultBaseEyeHeight) {
	if (DefaultBaseEyeHeight <= 0.0)
		return 0.0;
	return FClamp(1.0 - (CurrentEyeHeight / DefaultBaseEyeHeight), 0.0, 1.0);
}

final simulated function float GetPawnDuckFraction(Pawn P) {
	local bbPlayer bbP;
	bbP = bbPlayer(P);
	if (bbP != none) {
		return FClamp(bbP.IGPlus_HitDuckFraction(), 0.0, 1.0);
	} else {
		return CalcDuckFraction(P.EyeHeight, P.default.BaseEyeHeight);
	}
}

final simulated function float GetDummyDuckFraction(UTPlusDummy D) {
	return D.DuckFraction;
}

final simulated function float GetHeadHalfHeight(float DuckFrac) {
	return Lerp(DuckFrac, WSettingsRepl.HeadHalfHeight, 0);
}

final simulated function float GetBodyHalfHeight(float CollHeight, float DuckFrac) {
	return Lerp(DuckFrac,
		CollHeight - WSettingsRepl.HeadHalfHeight,
		(1.3 * 0.5) * CollHeight
	);
}

final simulated function float GetBodyOffsetZ(float CollHeight, float DuckFrac) {
	return Lerp(DuckFrac,
		-WSettingsRepl.HeadHalfHeight,
		-(0.7 * 0.5) * CollHeight
	);
}

final simulated function bool CheckHitboxInternal(
	vector HitLocation,
	vector Direction,
	vector HitboxCenter,
	float HitboxRadius,
	float HitboxHalfHeight,
	float TraceExtent
) {
	local ST_HitTestHelper HitActor;
	local vector HitLoc, HitNorm;
	local vector EndTrace, StartTrace;
	local vector BackwardHitLoc, BackwardHitNorm;
	local vector HitboxTraceStart;

	if (CollChecker == none || CollChecker.bDeleteMe)
		CollChecker = Spawn(class'ST_HitTestHelper', self, , HitboxCenter);

	CollChecker.SetCollision(true, false, false);
	CollChecker.SetCollisionSize(HitboxRadius, HitboxHalfHeight);
	CollChecker.SetLocation(HitboxCenter);

	EndTrace = HitLocation + Direction * TraceExtent;
	StartTrace = HitLocation - Direction * TraceExtent;

	if (Trace(BackwardHitLoc, BackwardHitNorm, StartTrace, HitLocation, false) == None)
		HitboxTraceStart = StartTrace;
	else
		HitboxTraceStart = BackwardHitLoc;

	foreach TraceActors(class'ST_HitTestHelper', HitActor, HitLoc, HitNorm, EndTrace, HitboxTraceStart) {
		if (HitActor == CollChecker) {
			CollChecker.SetCollision(false, false, false);
			return true;
		}
	}

	CollChecker.SetCollision(false, false, false);
	return false;
}

simulated function bool CheckHeadShot(Pawn P, vector HitLocation, vector Direction) {
	local float DuckFrac;
	local float BodyOffsetZ, BodyHalfHeight, HeadHH;
	local vector HitboxCenter;

	if (P == none)
		return false;

	if (HitLocation.Z - P.Location.Z <= 0.3 * P.CollisionHeight)
		return false;

	DuckFrac = GetPawnDuckFraction(P);
	BodyOffsetZ = GetBodyOffsetZ(P.CollisionHeight, DuckFrac);
	BodyHalfHeight = GetBodyHalfHeight(P.CollisionHeight, DuckFrac);
	HeadHH = GetHeadHalfHeight(DuckFrac);

	if (HeadHH <= 0.0)
		return false;

	HitboxCenter = P.Location + GetPawnHeadOffset(P, BodyOffsetZ + BodyHalfHeight + HeadHH);

	return CheckHitboxInternal(HitLocation, Direction, HitboxCenter,
		WSettingsRepl.HeadRadius, HeadHH, P.CollisionRadius + P.CollisionHeight);
}

// The middle of the head hitbox relative to the pawn. StandZ is its height,
// which the adaptive head keeps. The head stays inside the collision cylinder
// of radius CollRadius. With bDrawn, Drawn is the middle of the head as the
// model is drawn (IGPlus_HeadTween.Cur), blended through tweens.
simulated function vector GetHeadOffset(rotator Rot, name Seq, float Frame, bool bDrawn, vector Drawn,
	float StandZ, float CollRadius
) {
	if (WSettingsRepl.bEnableAnimationAdaptiveHeadHitbox == false)
		return vect(0,0,1) * StandZ;
	return class'IGPlus_HeadHitbox'.static.HeadOffset(Rot, Seq, Frame, StandZ,
		CollRadius - WSettingsRepl.HeadRadius, bDrawn, Drawn);
}

// The head offset of P as it stands now. A bbPlayer follows its tweens
// (IGPlus_HeadTween: on a client from the animation as drawn, on the server
// from UTPlusDummy). Other pawns use the animation's own frame.
simulated function vector GetPawnHeadOffset(Pawn P, float StandZ) {
	local IGPlus_HeadTween Tw;

	if (bbPlayer(P) != none)
		Tw = bbPlayer(P).IGPlus_HeadTween;
	if (Tw != none)
		return GetHeadOffset(P.Rotation, P.AnimSequence, P.AnimFrame, Tw.bCur, Tw.Cur, StandZ, P.CollisionRadius);
	return GetHeadOffset(P.Rotation, P.AnimSequence, P.AnimFrame, false, vect(0,0,0), StandZ, P.CollisionRadius);
}

// The reduced hitbox's two cylinders around P as CheckBodyShot and
// CheckHeadShot place them, for the hitbox debug view. HeadHH is 0 when P is
// fully crouched: then there is no head cylinder.
simulated function ReducedHitboxCylinders(Pawn P, out vector BodyCenter, out float BodyHH,
	out vector HeadCenter, out float HeadHH
) {
	local float DuckFrac, BodyOffsetZ;

	DuckFrac = GetPawnDuckFraction(P);
	BodyOffsetZ = GetBodyOffsetZ(P.CollisionHeight, DuckFrac);
	BodyHH = GetBodyHalfHeight(P.CollisionHeight, DuckFrac);
	HeadHH = GetHeadHalfHeight(DuckFrac);
	BodyCenter = P.Location + vect(0,0,1) * BodyOffsetZ;
	HeadCenter = P.Location + GetPawnHeadOffset(P, BodyOffsetZ + BodyHH + HeadHH);
}

simulated function bool CheckBodyShot(Pawn P, vector HitLocation, vector Direction, optional vector PositionOverride) {
	local float DuckFrac, HalfHeight, OffsetZ;
	local vector BasePosition;

	if (P == none)
		return false;

	DuckFrac = GetPawnDuckFraction(P);
	HalfHeight = GetBodyHalfHeight(P.CollisionHeight, DuckFrac);
	OffsetZ = GetBodyOffsetZ(P.CollisionHeight, DuckFrac);

	if (PositionOverride != vect(0,0,0))
		BasePosition = PositionOverride;
	else
		BasePosition = P.Location;

	return CheckHitboxInternal(HitLocation, Direction,
		BasePosition + vect(0,0,1) * OffsetZ,
		P.CollisionRadius, HalfHeight, P.CollisionRadius + P.CollisionHeight);
}

simulated function bool CheckHeadShotCompensated(UTPlusDummy D, vector HitLocation, vector Direction) {
	local float DuckFrac;
	local float BodyOffsetZ, BodyHalfHeight, HeadHH;
	local vector HitboxCenter;

	if (D == none || D.Actual == none)
		return false;

	DuckFrac = GetDummyDuckFraction(D);
	BodyOffsetZ = GetBodyOffsetZ(D.CollisionHeight, DuckFrac);
	BodyHalfHeight = GetBodyHalfHeight(D.CollisionHeight, DuckFrac);
	HeadHH = GetHeadHalfHeight(DuckFrac);

	if (HeadHH <= 0.0)
		return false;

	// The head as it was drawn at that moment, through tweens too
	// (UTPlusSnapshot.HeadDrawn).
	HitboxCenter = D.Location + GetHeadOffset(D.Rotation, D.CurrentAnimSequence, D.CurrentAnimFrame,
		D.bCurrentHeadDrawn, D.CurrentHeadDrawn, BodyOffsetZ + BodyHalfHeight + HeadHH, D.CollisionRadius);

	return CheckHitboxInternal(HitLocation, Direction, HitboxCenter,
		WSettingsRepl.HeadRadius, HeadHH, D.CollisionRadius + D.CollisionHeight);
}

simulated function bool CheckBodyShotCompensated(UTPlusDummy D, vector HitLocation, vector Direction) {
	local float DuckFrac, HalfHeight, OffsetZ;

	if (D == none || D.Actual == none)
		return false;

	DuckFrac = GetDummyDuckFraction(D);
	HalfHeight = GetBodyHalfHeight(D.CollisionHeight, DuckFrac);
	OffsetZ = GetBodyOffsetZ(D.CollisionHeight, DuckFrac);

	return CheckHitboxInternal(HitLocation, Direction,
		D.Location + vect(0,0,1) * OffsetZ,
		D.CollisionRadius, HalfHeight, D.CollisionRadius + D.CollisionHeight);
}

function float GetAverageTickRate() {
  return CachedTickRate;
}

// Helper function to check if a line segment intersects a cylinder
// Returns true if the line from Start to End passes within Radius of CylinderCenter
function bool LineIntersectsCylinder(vector Start, vector End, vector CylinderCenter, float Radius, float HalfHeight) {
    local vector ClosestPoint, LineDelta, ToCenter;
    local float LineLengthSq, T, DistXYSq, DistZ;

    LineDelta = End - Start;
    LineLengthSq = LineDelta dot LineDelta;
    if (LineLengthSq < 0.000001)
        return false;

    // Project cylinder center onto line
    ToCenter = CylinderCenter - Start;
    T = (ToCenter dot LineDelta) / LineLengthSq;
    T = FClamp(T, 0.0, 1.0);

    ClosestPoint = Start + LineDelta * T;

    // Check distance from closest point to cylinder center
    DistXYSq = Square(ClosestPoint.X - CylinderCenter.X) + Square(ClosestPoint.Y - CylinderCenter.Y);
    DistZ = Abs(ClosestPoint.Z - CylinderCenter.Z);

    return (DistXYSq <= Square(Radius) && DistZ <= HalfHeight);
}

function bool PointInsideCylinder(vector P, vector CylinderCenter, float Radius, float HalfHeight) {
	local float DistXYSq;

	DistXYSq = Square(P.X - CylinderCenter.X) + Square(P.Y - CylinderCenter.Y);
	return (DistXYSq <= Square(Radius) && Abs(P.Z - CylinderCenter.Z) <= HalfHeight);
}

// Uses mover history at the same rewind time as pawn compensation.
function bool ShouldIgnoreCompensatedSelfBaseHit(
	Pawn Shooter,
	vector StartTrace,
	vector HitLocation,
	int RewindPing
) {
	local Mover BaseMover;
	local vector HistoricalMoverLoc;
	local bool bHasHistorical;
	local vector ShotDir;

	if (Shooter == None)
		return false;

	BaseMover = Mover(Shooter.Base);
	if (BaseMover == None)
		return false;

	HistoricalMoverLoc = BaseMover.Location;
	bHasHistorical = GetHistoricalMoverLocationForRewind(Shooter, BaseMover, RewindPing, HistoricalMoverLoc);
	if (!bHasHistorical)
		return false;

	// Our mover proxy is cylindrical while real movers are brush geometry. When
	// the shooter rides an upward mover, compensated muzzle origins can land
	// inside this proxy even when the actual shot should clear the lift.
	ShotDir = Normal(HitLocation - StartTrace);
	if (ShotDir.Z >= 0.0 &&
		PointInsideCylinder(
			StartTrace,
			HistoricalMoverLoc,
			BaseMover.CollisionRadius,
			BaseMover.CollisionHeight
		)
	) {
		return true;
	}

	// Ignore a self-base hit only if the shot segment does not intersect the
	// mover at the same historical rewind frame.
	return !LineIntersectsCylinder(
		StartTrace,
		HitLocation,
		HistoricalMoverLoc,
		BaseMover.CollisionRadius,
		BaseMover.CollisionHeight
	);
}

function bool GetHistoricalMoverLocationForRewind(
	Pawn Shooter,
	Mover M,
	int RewindPing,
	out vector HistoricalMoverLoc
) {
	local bbPlayer bbShooter;
	local UTPure PureRef;
	local ST_MoverDummy MD;
	local float TargetTimeStamp;

	if (M == None || Shooter == None || RewindPing <= 0)
		return false;

	bbShooter = bbPlayer(Shooter);
	if (bbShooter == None)
		return false;

	PureRef = bbShooter.zzUTPure;
	if (PureRef == None)
		return false;

	MD = PureRef.FindMoverDummy(M);
	if (MD == None)
		return false;

	TargetTimeStamp = Level.TimeSeconds - 0.001 * float(RewindPing) * Level.TimeDilation;
	HistoricalMoverLoc = MD.GetHistoricalLocation(TargetTimeStamp);
	return true;
}

function int ResolveSelfBaseSamplePing(Pawn Shooter, int RewindPing) {
	local int OneWayPing;

	if (Shooter == None)
		return RewindPing;

	// For own-base occlusion we want the lift frame the shooter saw when firing,
	// so use one-way latency instead of target rewind timeline.
	OneWayPing = int(IGPlus_GetOneWayLatencyMs(Shooter));
	if (OneWayPing > 0)
		return OneWayPing;

	return RewindPing;
}

// Check for beam weapon (PBolt/Pulse Gun) collisions during simulation
// Returns true if the translocator was hit
function bool CheckSimulationBeamCollisions(ST_TranslocatorTarget TTarget, float DeltaTime) {
    local PBolt Bolt;
    local vector BeamStart, BeamEnd, BeamDir;
    local float BeamSize;
    local vector TargetDelta;
    local float TargetExtent;
    local float MaxReach;
    local float MaxReachSq;
    local float MomentumAmount;
    local int DamageAmount;
    local name BeamDamageType;

    if (TTarget == None || TTarget.bDeleteMe)
        return true;

    if (WSettingsRepl == none || DeltaTime <= 0.0)
        return false;

    TargetExtent = FMax(TTarget.CollisionRadius, TTarget.CollisionHeight);
    DamageAmount = Max(1, int(WSettingsRepl.PulseBoltDPS * DeltaTime));

    // Find all active PBolt beams
    foreach AllActors(class'PBolt', Bolt) {
        if (Bolt == None || Bolt.bDeleteMe)
            continue;

        // Skip bolts from the same player
        if (Bolt.Instigator == TTarget.Instigator)
            continue;

        BeamSize = Bolt.BeamSize;
        if (BeamSize <= 0.0)
            continue;

        MaxReach = BeamSize + TargetExtent;
        MaxReachSq = MaxReach * MaxReach;

        // Get beam direction from rotation
        BeamDir = vector(Bolt.Rotation);
        BeamStart = Bolt.Location;
        BeamEnd = Bolt.Location + BeamDir * BeamSize;
        TargetDelta = TTarget.Location - BeamStart;
        if ((TargetDelta dot TargetDelta) > MaxReachSq)
            continue;

        // Check if the beam intersects the translocator
        if (LineIntersectsCylinder(BeamStart, BeamEnd, TTarget.Location,
                                   TTarget.CollisionRadius, TTarget.CollisionHeight)) {
            // Apply pulse gun damage using current weapon settings.
            MomentumAmount = WSettingsRepl.PulseBoltMomentum * Bolt.MomentumTransfer * DeltaTime;
            if (Bolt.MyDamageType == '')
                BeamDamageType = 'zapped';
            else
                BeamDamageType = Bolt.MyDamageType;

            TTarget.TakeDamage(
                DamageAmount,
                Bolt.Instigator,
                TTarget.Location,
                BeamDir * MomentumAmount,
                BeamDamageType
            );

            if (TTarget == None || TTarget.bDeleteMe)
                return true;
        }
    }

    return false;
}

function bool CheckSimulationProjectileCollisions(ST_TranslocatorTarget TTarget, UTPure PureRef) {
    local ST_ProjectileDummy PD;
    local ST_ShockProj ShockProj;
    local Projectile P;
    local vector Delta, HitNormal;
    local float CombinedRadius, CombinedHeight, CombinedRadiusSq;
    local float DistXYSq, DistZ;

    if (TTarget == None || TTarget.bDeleteMe)
        return true;

    // Check compensated shock projectile dummies at historical positions
    for (PD = PureRef.ProjDummies; PD != None; PD = PD.Next) {
        if (!PD.bCompActive || PD.Actual == None || PD.Actual.bDeleteMe)
            continue;

        ShockProj = ST_ShockProj(PD.Actual);
        if (ShockProj == None)
            continue;

        Delta = TTarget.Location - PD.Location;
        CombinedRadius = TTarget.CollisionRadius + PD.CollisionRadius;
        CombinedHeight = TTarget.CollisionHeight + PD.CollisionHeight;
        CombinedRadiusSq = CombinedRadius * CombinedRadius;
        DistXYSq = Delta.X * Delta.X + Delta.Y * Delta.Y;
        DistZ = Abs(Delta.Z);

        if (DistXYSq <= CombinedRadiusSq && DistZ <= CombinedHeight) {
            ShockProj.SetLocation(PD.Location);
            ShockProj.Explode(PD.Location, Normal(Delta));
            if (TTarget == None || TTarget.bDeleteMe)
                return true;
        }
    }

    // Check non-registered projectiles at current positions
    foreach TTarget.RadiusActors(class'Projectile', P, TTarget.CollisionRadius + 100) {
        if (P == None || P.bDeleteMe || P == TTarget)
            continue;
        if (P.Instigator == TTarget.Instigator)
            continue;
        if (P.IsA('ShockProj') || P.IsA('TranslocatorTarget'))
            continue;

        Delta = TTarget.Location - P.Location;
        CombinedRadius = TTarget.CollisionRadius + P.CollisionRadius;
        CombinedHeight = TTarget.CollisionHeight + P.CollisionHeight;
        CombinedRadiusSq = CombinedRadius * CombinedRadius;
        DistXYSq = Delta.X * Delta.X + Delta.Y * Delta.Y;
        DistZ = Abs(Delta.Z);

        if (DistXYSq > CombinedRadiusSq || DistZ > CombinedHeight)
            continue;

        HitNormal = Normal(Delta);

        // Splash projectiles — let their Explode() handle damage via HurtRadius
        if (P.IsA('RocketMk2') || P.IsA('Razor2Alt') || P.IsA('FlakSlug')) {
            P.Explode(P.Location, HitNormal);
        }
        // Direct-damage projectiles — apply damage from projectile properties, then clean up
        else {
            TTarget.TakeDamage(P.Damage, P.Instigator, TTarget.Location,
                Normal(P.Velocity) * P.MomentumTransfer, P.MyDamageType);
            if (P.IsA('PlasmaSphere'))
                P.Explode(P.Location, HitNormal);
            else
                P.Destroy();
        }

        if (TTarget == None || TTarget.bDeleteMe)
            return true;
    }

    return false;
}

function SimulateProjectileWithHistory(ST_TranslocatorTarget TTarget, int Ping) {
    local float GameDeltaTime;
    local float RealDeltaTime;
    local float SimPing;
    local float RealTimeRemaining;
    local float AccumulatedGameTime;
    local int HistoryInterval;
    local UTPure PureRef;
    local vector CurrentPos;
    local vector Delta;
    local float MinMovementSquared;
    local float TotalGameTime;
    local float ExplosionMaxAge;
    local int HistorySize;

    if (TTarget == None || TTarget.bDeleteMe)
        return;

    PureRef = bbPlayer(TTarget.Instigator).zzUTPure;

    SimPing = float(Ping);

    // Cap ping compensation
    if (SimPing > WeaponSettings.PingCompensationMax)
        SimPing = WeaponSettings.PingCompensationMax;

    if (SimPing <= 0.0)
        return;
    
    ExplosionMaxAge = SimPing * 0.002;

    // Pre-calculate squared threshold
    MinMovementSquared = 0.01;

    // Store initial position BEFORE simulation
    CurrentPos = TTarget.Location;

    // TotalSimulationTime is in game time (for comparison with ServerTimeSinceTargetSpawn)
    TotalGameTime = SimPing * 0.001 * Level.TimeDilation;
    TTarget.InitSimulationHistory(CurrentPos, 0.0, TotalGameTime);

    // Calculate time steps
    // RealDeltaTime: how much real time passes per iteration (undilated)
    // GameDeltaTime: how much game time passes per iteration (dilated)
    RealDeltaTime = SimPing * 0.001;
    RealDeltaTime = RealDeltaTime / (int(RealDeltaTime * GetAverageTickRate()) + 1);
    GameDeltaTime = RealDeltaTime * Level.TimeDilation;

    HistorySize = TTarget.MaxHistorySteps;
    HistoryInterval = Max(1, int(SimPing / float(HistorySize - 1)));
    RealTimeRemaining = SimPing;
    AccumulatedGameTime = 0.0;

    while (RealTimeRemaining > 0.0 && TTarget != None && !TTarget.bDeleteMe) {
        PureRef.CompensateFor(int(RealTimeRemaining), TTarget.Instigator);

        CurrentPos = TTarget.Location;

        TTarget.AutonomousPhysics(GameDeltaTime);

        // Check for collisions with compensated projectiles (shock balls, etc.)
        if (CheckSimulationProjectileCollisions(TTarget, PureRef)) {
            PureRef.EndCompensation();
            return; // Translocator was destroyed or affected
        }

        // Check for beam weapon collisions (pulse gun)
        if (CheckSimulationBeamCollisions(TTarget, GameDeltaTime)) {
            PureRef.EndCompensation();
            return; // Translocator was destroyed by beam
        }

        // Check for recent shock combo explosions
        // MaxAge covers the simulation window plus a small buffer
        if (CheckRecentExplosions(TTarget, ExplosionMaxAge)) {
            PureRef.EndCompensation();
            return; // Translocator was destroyed by explosion
        }

        // Decrement by real time (undilated)
        RealTimeRemaining -= RealDeltaTime * 1000.0;
        // Track game time for history (dilated)
        AccumulatedGameTime += GameDeltaTime * 1000.0;

        Delta = TTarget.Location - CurrentPos;
        if ((Delta.X * Delta.X + Delta.Y * Delta.Y + Delta.Z * Delta.Z) > MinMovementSquared) {
            if (AccumulatedGameTime >= HistoryInterval * (TTarget.HistoryCount - 1) &&
                TTarget.HistoryCount < HistorySize) {
                TTarget.AddSimulationHistoryStep(TTarget.Location, AccumulatedGameTime * 0.001);
            }
        }

        PureRef.EndCompensation();
    }

    // Store final simulated position
    if (TTarget != None && TTarget.HistoryCount < HistorySize) {
        TTarget.AddSimulationHistoryStep(TTarget.Location, TTarget.TotalSimulationTime);
    }
}

// CatchUpMs: catch up this much instead of the shooter's one-way ping (a
// flak slug's chunks: what was left of the slug's own catch-up).
// Returns the catch-up in ms, 0 if none ran.
function float SimulateProjectile(Projectile P, int Ping, optional float CatchUpMs) {
  local float DeltaTime;
  local float SimPing;
  local float InterpMs;
  local UTPure PureRef;
  local IGPlus_LiftShot LS;
  local float TotalMs;
  local int Steps, Step;
  local vector PathStart, PathEnd, PrevLoc;
  local bool bPathEnded, bWasHidden;
  local class<Projectile> PathClass;
  local Pawn Shooter;
  local float PathSpeed;

  // Early exit if the projectile is already destroyed
  if (P == None || P.bDeleteMe)
    return 0;
  LS = class'IGPlus_LiftShot'.static.Of(P);
  PathStart = P.Location;
  PathClass = P.Class;
  Shooter = P.Instigator;
  PathSpeed = VSize(P.Velocity);
  bWasHidden = P.bHidden;

  PureRef = bbPlayer(P.Instigator).zzUTPure;

  if (CatchUpMs > 0.0) {
    SimPing = CatchUpMs;
  } else {
    InterpMs = IGPlus_GetTickInterpDelayMs(P.Instigator);
    // The shot's move ran one way plus the Adaptive Buffering delay after it
    // was made. Half the ping holds half that delay: add the other half.
    SimPing = (Ping + bbPlayer(P.Instigator).IGPlus_ABDelayMs) * 0.5 + InterpMs;
  }

  // Cap ping compensation: the cap holds the ping, the delays of our own
  // features go on top (bbPlayer.IGPlus_RewindExtraMs, one way: half the queue delay).
  if (SimPing > WeaponSettings.PingCompensationMax + bbPlayer(P.Instigator).IGPlus_RewindExtraMs(0.5))
        SimPing = WeaponSettings.PingCompensationMax + bbPlayer(P.Instigator).IGPlus_RewindExtraMs(0.5);

  if (SimPing <= 0.0)
    return 0;

  DeltaTime = 0.001*SimPing*Level.TimeDilation;

  // The steps are counted. DeltaTime is game time and SimPing is real time:
  // taking the one off the other ended the loop a step or two early at a
  // game speed of 1.1 (from 143 ping on), and what a float leaves over added
  // a step at some pings at a game speed of 1.
  Steps = int(DeltaTime * GetAverageTickRate()) + 1;
  DeltaTime = DeltaTime / Steps;

  if (DeltaTime <= 0.0)
    return 0;

  TotalMs = SimPing;
  for (Step = 0; Step < Steps; Step++) {
    if (P == None || P.bDeleteMe) {
        break;
      }

    // What is left to fly, in real time: the players stand where they were then.
    SimPing = TotalMs * float(Steps - Step) / float(Steps);
    PureRef.CompensateFor(int(SimPing), P.Instigator);
    IGPlus_CatchUpProjectile = P;
    IGPlus_CatchUpLeftMs = TotalMs * float(Steps - Step - 1) / float(Steps);
    PrevLoc = P.Location;
    // From a moving lift (Push-Safe Aim): against the shooter's lift where
    // the shooter's screen has it.
    if (LS != None && class'IGPlus_LiftShot'.static.Of(P) == LS)
      LS.Fly(DeltaTime, TotalMs - SimPing);
    else
      P.AutonomousPhysics(DeltaTime);
    // Where it hit something (a chunk is hidden, a rocket explodes).
    if (!bPathEnded) {
      if (P == None) {
        PathEnd = PrevLoc;
        bPathEnded = true;
      } else if (P.bDeleteMe || (P.bHidden && !bWasHidden)) {
        PathEnd = P.Location;
        bPathEnded = true;
      }
    }
    PureRef.EndCompensation();
  }
  IGPlus_CatchUpProjectile = None;
  if (LS != None && class'IGPlus_LiftShot'.static.Of(P) == LS)
    LS.FastForwarded(TotalMs);
  if (!bPathEnded && P != None)
    PathEnd = P.Location;
  IGPlus_SendSkippedPath(P, PathClass, Shooter, PathStart, PathEnd, PathSpeed, bPathEnded, TotalMs * 0.001 * Level.TimeDilation);
  return TotalMs;
}

// The catch-up above flew the projectile ahead before any other player got
// it. One that flies on carries the spot it left from (IGPlus_SkipStart):
// other players draw it from there and let it catch up (IGPlus_Glide). A flak
// chunk that hit something during the catch-up is never sent to anyone but
// the shooter: other players get it drawn from the gun to the hit spot on the
// same curve as the rest of the volley (IGPlus_SkippedPath). Projectiles that
// end in the catch-up otherwise (a rocket's blast) show only their end.
// CatchUpS: the catch-up's length in seconds.
function IGPlus_SendSkippedPath(Projectile P, class<Projectile> PathClass, Pawn Shooter,
    vector PathStart, vector PathEnd, float PathSpeed, bool bEnded, float CatchUpS) {
  local IGPlus_SkippedPath S;

  if (VSize(PathEnd - PathStart) < 24.0)
    return;
  // A slug's blast chunks did not leave the gun.
  if (ST_UTChunk(P) != None && ST_UTChunk(P).IGPlus_bFromSlug)
    return;
  if (bEnded == false) {
    if (ST_RocketMk2(P) != None)
      ST_RocketMk2(P).IGPlus_SkipStart = PathStart;
    else if (ST_UT_SeekingRocket(P) != None)
      ST_UT_SeekingRocket(P).IGPlus_SkipStart = PathStart;
    else if (ST_UT_Grenade(P) != None)
      ST_UT_Grenade(P).IGPlus_SkipStart = PathStart;
    else if (ST_FlakSlug(P) != None)
      ST_FlakSlug(P).IGPlus_SkipStart = PathStart;
    else if (ST_Razor2(P) != None)
      ST_Razor2(P).IGPlus_SkipStart = PathStart;
    else if (ST_Razor2Alt(P) != None)
      ST_Razor2Alt(P).IGPlus_SkipStart = PathStart;
    else if (ST_UT_BioGel(P) != None)
      ST_UT_BioGel(P).IGPlus_SkipStart = PathStart;
    else if (ST_UTChunk(P) != None) {
      ST_UTChunk(P).IGPlus_SkipStart = PathStart;
      // If it hits something while other players still draw it behind, they
      // get the hit spot (ST_UTChunk.ProcessTouch) and draw it on to there.
      ST_UTChunk(P).IGPlus_SkipSpeed = PathSpeed;
      ST_UTChunk(P).IGPlus_SkipCatchUp = CatchUpS;
      ST_UTChunk(P).IGPlus_SkipUntil = Level.TimeSeconds
        + (class'IGPlus_Glide'.static.GlideTimeFor(CatchUpS / Level.TimeDilation) + 0.05) * Level.TimeDilation;
    }
    return;
  }
  if (ClassIsChildOf(PathClass, class'UTChunk') == false)
    return;
  S = Spawn(class'IGPlus_SkippedPath', Shooter, '', PathEnd);
  if (S == None)
    return;
  S.PathStart = PathStart;
  S.PathSpeed = PathSpeed;
  S.PathClass = PathClass;
  S.PathCatchUp = CatchUpS;
  // Other players who already got the chunk drop their copy for the replay.
  if (P != None && P.bDeleteMe == false)
    S.PathActor = P;
}

function BatchSimulateProjectiles(Projectile Projectiles[6], int NumProjectiles, int Ping) {
  local float DeltaTime;
  local float SimPing;
  local float InterpMs;
  local UTPure PureRef;
  local int i, Steps, Step;
  local bool bAnyAlive;
  local float TotalMs;
  local vector PathStart[6], PathEnd[6], PrevLoc;
  local byte PathEnded[6];
  local class<Projectile> PathClass[6];
  local float PathSpeed[6];
  local Pawn Shooter;

  if (NumProjectiles == 0 || Projectiles[0] == None)
    return;
  Shooter = Projectiles[0].Instigator;
  for (i = 0; i < NumProjectiles; i++) {
    if (Projectiles[i] == None)
      continue;
    PathStart[i] = Projectiles[i].Location;
    PathClass[i] = Projectiles[i].Class;
    PathSpeed[i] = VSize(Projectiles[i].Velocity);
  }

  PureRef = bbPlayer(Projectiles[0].Instigator).zzUTPure;

  InterpMs = IGPlus_GetTickInterpDelayMs(Projectiles[0].Instigator);
  // Simulate only 1-way latency, with the other half of the Adaptive
  // Buffering delay (see SimulateProjectile).
  SimPing = (Ping + bbPlayer(Projectiles[0].Instigator).IGPlus_ABDelayMs) * 0.5 + InterpMs;
  
  // (The cap holds the ping, the delays go on top: see SimulateProjectile.)
  if (SimPing > WeaponSettings.PingCompensationMax + bbPlayer(Projectiles[0].Instigator).IGPlus_RewindExtraMs(0.5))
    SimPing = WeaponSettings.PingCompensationMax + bbPlayer(Projectiles[0].Instigator).IGPlus_RewindExtraMs(0.5);
    
  if (SimPing <= 0.0)
    return;

  DeltaTime = 0.001*SimPing*Level.TimeDilation;

  // (The steps are counted: see SimulateProjectile.)
  Steps = int(DeltaTime * GetAverageTickRate()) + 1;
  DeltaTime = DeltaTime / Steps;

  if (DeltaTime <= 0.0)
    return;

  TotalMs = SimPing;
  for (Step = 0; Step < Steps; Step++) {
    SimPing = TotalMs * float(Steps - Step) / float(Steps);
    bAnyAlive = false;
    
    for (i = 0; i < NumProjectiles; i++) {
      if (Projectiles[i] != None && !Projectiles[i].bDeleteMe) {
        bAnyAlive = true;
        break;
      }
    }
    
    if (!bAnyAlive)
      break;
    
    PureRef.CompensateFor(int(SimPing), Projectiles[0].Instigator);
    for (i = 0; i < NumProjectiles; i++) {
      if (Projectiles[i] != None && !Projectiles[i].bDeleteMe) {
        PrevLoc = Projectiles[i].Location;
        // From a moving lift (Push-Safe Aim): against the shooter's lift
        // where the shooter's screen has it.
        if (class'IGPlus_LiftShot'.static.Of(Projectiles[i]) != None)
          class'IGPlus_LiftShot'.static.Of(Projectiles[i]).Fly(DeltaTime, TotalMs - SimPing);
        else
          Projectiles[i].AutonomousPhysics(DeltaTime);
        if (PathEnded[i] == 0) {
          if (Projectiles[i] == None) {
            PathEnd[i] = PrevLoc;
            PathEnded[i] = 1;
          } else if (Projectiles[i].bDeleteMe) {
            PathEnd[i] = Projectiles[i].Location;
            PathEnded[i] = 1;
          }
        }
      }
    }

    PureRef.EndCompensation();
  }

  for (i = 0; i < NumProjectiles; i++)
    if (Projectiles[i] != None && class'IGPlus_LiftShot'.static.Of(Projectiles[i]) != None)
      class'IGPlus_LiftShot'.static.Of(Projectiles[i]).FastForwarded(TotalMs);
  for (i = 0; i < NumProjectiles; i++) {
    if (PathClass[i] == None)
      continue;
    if (PathEnded[i] == 0 && Projectiles[i] != None)
      PathEnd[i] = Projectiles[i].Location;
    IGPlus_SendSkippedPath(Projectiles[i], PathClass[i], Shooter, PathStart[i], PathEnd[i], PathSpeed[i], PathEnded[i] != 0, TotalMs * 0.001 * Level.TimeDilation);
  }
}

simulated function Actor TraceShotInternal(
	out vector HitLocation,
	out vector HitNormal,
	vector EndTrace,
	vector StartTrace,
	Pawn PawnOwner,
	int RewindPing,
	bool bWeaponShock,
	bool bSProjBlocks,
	bool bCompensated
) {
	local Actor A, Other;
	local Pawn P;
	local vector Dir;
	local UTPlusDummy D;
	local ST_ProjectileDummy PD;

	Dir = Normal(EndTrace - StartTrace);

	foreach TraceActors(class'Actor', A, HitLocation, HitNormal, EndTrace, StartTrace) {
		if (A == PawnOwner)
			continue;

		if (bCompensated && A.IsA('UTPlusDummy')) {
			D = UTPlusDummy(A);
			if (D.Actual != PawnOwner) {
				if (D.AdjustHitLocation(HitLocation, EndTrace - StartTrace)) {
					if (CheckBodyShotCompensated(D, HitLocation, Dir) == false &&
						CheckHeadShotCompensated(D, HitLocation, Dir) == false)
						continue;
					Other = D.Actual;
					break;
				}
			}
			continue;
		}

		if (bCompensated && A.IsA('ST_ProjectileDummy')) {
			PD = ST_ProjectileDummy(A);
			if (PD.Actual != None) {
				if (PD.Actual.IsA('ST_ShockProj')) {
					if (bWeaponShock || bSProjBlocks) {
						Other = PD.Actual;
						break;
					}
				} else if (PD.Actual.IsA('ST_TranslocatorTarget')) {
					Other = PD.Actual;
					break;
				}
			}
			continue;
		}

		if (!bCompensated) {
			P = Pawn(A);
			if (P != none) {
				if (P.AdjustHitLocation(HitLocation, EndTrace - StartTrace) == false)
					continue;
				if (CheckBodyShot(P, HitLocation, Dir) == false &&
					CheckHeadShot(P, HitLocation, Dir) == false)
					continue;
				Other = A;
				break;
			}
		}

				if ((A == Level) || (Mover(A) != None) || A.bProjTarget || (A.bBlockPlayers && A.bBlockActors)) {
					// If compensated muzzle origin clips into the instigator's own mover, skip
					// only the immediate self-base hit so the ray can continue normally.
					if (Mover(A) != None && bbPlayer(PawnOwner) != None && A == bbPlayer(PawnOwner).IGPlus_OwnLift()
						&& bbPlayer(PawnOwner).IGPlus_OwnLiftShotShift != vect(0,0,0))
						continue;
					if (bCompensated && A == PawnOwner.Base && Mover(A) != None) {
						if (ShouldIgnoreCompensatedSelfBaseHit(PawnOwner, StartTrace, HitLocation, ResolveSelfBaseSamplePing(PawnOwner, RewindPing)))
							continue;
					}
					if (bSProjBlocks || A.IsA('ShockProj') == false || bWeaponShock) {
						Other = A;
						break;
			}
		}
	}

	return Other;
}

simulated function Actor TraceShot(out vector HitLocation, out vector HitNormal, vector EndTrace, vector StartTrace, Pawn PawnOwner)
{
	local Actor Other;
	local bool bSProjBlocks;
	local bool bWeaponShock;
	local bbPlayer bbP;
	local int Ping;
	local UTPure PureRef;
	local float EffectivePing;

	Ping = 0;

	if (PawnOwner != None) {
		bbP = bbPlayer(PawnOwner);

		if (bbP != None) {
			PureRef = bbP.zzUTPure;
			EffectivePing = IGPlus_GetHitscanRewindMs(PawnOwner);
			Ping = int(EffectivePing);
		}

		bWeaponShock = (PawnOwner.Weapon != none && PawnOwner.Weapon.IsA('ShockRifle'));
	}

	bSProjBlocks = WSettingsRepl.ShockProjectileBlockBullets;

	if (WSettingsRepl.bEnablePingCompensation && bbP != none) {
		PureRef.CompensateFor(Ping, PawnOwner, true, , true);
		Other = TraceShotInternal(
			HitLocation,
			HitNormal,
			EndTrace,
			StartTrace,
			PawnOwner,
			Ping,
			bWeaponShock,
			bSProjBlocks,
			true
		);
		PureRef.EndCompensation();
		return Other;
	}

	return TraceShotInternal(
		HitLocation,
		HitNormal,
		EndTrace,
		StartTrace,
		PawnOwner,
		0,
		bWeaponShock,
		bSProjBlocks,
		false
	);
}

simulated function Actor TraceShotClient(out vector HitLocation, out vector HitNormal, vector EndTrace, vector StartTrace, Pawn PawnOwner)
{
	local bool bSProjBlocks;
	local bool bWeaponShock;

	bSProjBlocks = WSettingsRepl.ShockProjectileBlockBullets;
	bWeaponShock = (PawnOwner.Weapon != none && PawnOwner.Weapon.IsA('ShockRifle'));

	return TraceShotInternal(
		HitLocation,
		HitNormal,
		EndTrace,
		StartTrace,
		PawnOwner,
		0,
		bWeaponShock,
		bSProjBlocks,
		false
	);
}

// Quantize view to the 16-bit precision the ServerMove packs, so client
// prediction and the server replay start from the same aim.
simulated function rotator IGPlus_DetQuantizeView(rotator InRot) {
	local rotator Q;
	local int PitchSigned;
	PitchSigned = InRot.Pitch << 16 >> 16;
	PitchSigned = Clamp(PitchSigned, -16384, 16383);
	Q.Pitch = PitchSigned;
	Q.Yaw = InRot.Yaw & 0xFFFF;
	Q.Roll = 0;
	return Q;
}

defaultproperties {

}
