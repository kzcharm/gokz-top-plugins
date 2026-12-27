// Use the very same polygon that the timer selected for this BSP and mode.
void Review_Geometry(SplitMarker mark)
{
	for (int axis = 0; axis < 3; axis++)
	{
		float low = mark.xyz[axis], high = low;
		for (int i = 1; i < mark.count; i++)
		{
			float v = mark.xyz[3 * i + axis];
			if (v < low) low = v;
			if (v > high) high = v;
		}
		mark.center[axis] = (low + high) * 0.5;
		if (axis == 2) mark.flat = high - low < 0.02;
	}
	if (mark.flat) Outline_PatchAnchor(mark, mark.center);
}

// A clear hull can still be inside a course transfer, a reset or a timer zone.
static bool sUnsafe;
public bool Review_CheckTrigger(int entity)
{
	if (entity <= MaxClients || !IsValidEntity(entity)) return true;
	char name[96];
	GetEntityClassname(entity, name, sizeof(name));
	if (StrEqual(name, "trigger_multiple"))
	{
		GetEntPropString(entity, Prop_Data, "m_iName", name, sizeof(name));
		if (StrContains(name, GOKZ_TELEPORT_TRIGGER_NAME, false) != 0
			&& StrContains(name, "startzone", false) < 0 && StrContains(name, "endzone", false) < 0) return true;
	}
	else if (!StrEqual(name, "trigger_teleport") && !StrEqual(name, "trigger_hurt")
		&& !StrEqual(name, "trigger_push")) return true;
	if (HasEntProp(entity, Prop_Data, "m_bDisabled") && GetEntProp(entity, Prop_Data, "m_bDisabled")) return true;
	TR_ClipCurrentRayToEntity(MASK_ALL, entity);
	sUnsafe = TR_DidHit();
	return !sUnsafe;
}

static bool Review_Stand(float at[3], const float focus[3], bool onPatch)
{
	float start[3], end[3];
	start = at;
	end = at;
	start[2] += onPatch ? 8.0 : 32.0;
	end[2] -= onPatch ? 3.0 : 152.0;
	Handle trace = TR_TraceRayFilterEx(start, end, MASK_PLAYERSOLID, RayType_EndPoint, TraceEntityFilterPlayers);
	bool clear = TR_DidHit(trace) && !TR_StartSolid(trace);
	if (clear)
	{
		float normal[3], floor[3];
		TR_GetPlaneNormal(trace, normal);
		TR_GetEndPosition(floor, trace);
		clear = normal[2] >= 0.99 && (!onPatch || FloatAbs(floor[2] - at[2]) < 1.0);
		at[2] = floor[2] + 1.0;
	}
	delete trace;
	if (!clear || !IsSpawnValid(at)) return false;

	// Reject views through walls and other floors, even when the XY target matches.
	start = at;
	start[2] += 64.0;
	trace = TR_TraceRayFilterEx(start, focus, MASK_PLAYERSOLID, RayType_EndPoint, TraceEntityFilterPlayers);
	clear = !TR_DidHit(trace);
	delete trace;
	if (!clear) return false;

	sUnsafe = false;
	end = at;
	end[2] -= 1.0;
	TR_EnumerateEntitiesHull(at, end, PLAYER_MINS, PLAYER_MAXS, PARTITION_TRIGGER_EDICTS, Review_CheckTrigger);
	return !sUnsafe;
}

bool Review_Viewpoint(const SplitMarker mark, float at[3], float angles[3])
{
	float focus[3];
	focus = mark.center;
	if (mark.flat) focus[2] += 10.0;

	// Stand within the landing first. A gate can span empty air and a
	// teleporter must be viewed from outside its trigger. Try the approach
	// side first, then nearby solid ground facing the selected split.
	static const float offsets[][2] =
	{
		{-1.0, 0.0}, {1.0, 0.0}, {-0.707, 0.707}, {-0.707, -0.707},
		{0.0, 1.0}, {0.0, -1.0}, {0.707, 0.707}, {0.707, -0.707}
	};
	static const float radius[] = {56.0, 24.0, 0.0, 88.0, 144.0, 208.0, 40.0, 272.0};
	int axis = mark.kind == Split_Gate ? mark.axis : 0;
	int sign = mark.kind == Split_Gate ? mark.sign : 1;
	for (int r = mark.kind == Split_Landing ? 0 : 3; r < sizeof(radius); r++)
	{
		int tries = radius[r] == 0.0 ? 1 : sizeof(offsets);
		for (int i = 0; i < tries; i++)
		{
			at = mark.center;
			at[axis] += radius[r] * offsets[i][0] * sign;
			at[1 - axis] += radius[r] * offsets[i][1];
			if (r < 3 && !Detect_Overlaps(mark, 0, 1, at[0], at[1], 0.1, 0.1)) continue;
			if (!Review_Stand(at, focus, r < 3)) continue;
			float direction[3];
			SubtractVectors(focus, at, direction);
			direction[2] -= 64.0;
			GetVectorAngles(direction, angles);
			return true;
		}
	}
	return false;
}
