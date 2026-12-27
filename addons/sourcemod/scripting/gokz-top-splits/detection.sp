#include <dhooks>

// Only compare the endpoints of a single physical PlayerMove. A positional
// Teleport invalidates the sweep even if its displacement is very small.
static Handle s_TeleportHook;
static bool s_Hooked[MAXPLAYERS + 1];
static int s_BlockedThrough[MAXPLAYERS + 1];
static bool s_Moving[MAXPLAYERS + 1];
static float s_From[MAXPLAYERS + 1][3];

// The layout is immutable for a run. Avoid copying every polygon every tick.
static int s_Cached[MAXPLAYERS + 1];
static SplitKind s_Kind[MAXPLAYERS + 1][MAX_SPLITS];
static int s_Axis[MAXPLAYERS + 1][MAX_SPLITS];
static int s_Sign[MAXPLAYERS + 1][MAX_SPLITS];
static float s_Plane[MAXPLAYERS + 1][MAX_SPLITS];

enum struct TransferTouch
{
	int triggerRef;
	int tick;
	int index;
	int entryMS;
	float entry[3];
	bool moved;
}
static TransferTouch s_Touch[MAXPLAYERS + 1];

void Detect_Break(int client)
{
	s_Touch[client].triggerRef = INVALID_ENT_REFERENCE;
	s_Moving[client] = false;
	s_BlockedThrough[client] = GetGameTickCount() + 1;
}

void Detect_Reset(int client)
{
	s_Touch[client].triggerRef = INVALID_ENT_REFERENCE;
	s_Moving[client] = false;
	s_Cached[client] = 0;
}

void Detect_Client(int client)
{
	Detect_Reset(client);
	s_BlockedThrough[client] = -1;
	s_Hooked[client] = false;
	if (IsFakeClient(client)) return;
	if (s_TeleportHook == null)
	{
		GameData data = new GameData("sdktools.games");
		int offset = data == null ? -1 : data.GetOffset("Teleport");
		delete data;
		if (offset < 0)
		{
			SetFailState("Missing SDKTools Teleport offset");
			return;
		}
		s_TeleportHook = DHookCreate(offset, HookType_Entity, ReturnType_Void, ThisPointer_CBaseEntity, Detect_Teleported);
		DHookAddParam(s_TeleportHook, HookParamType_VectorPtr);
		DHookAddParam(s_TeleportHook, HookParamType_ObjectPtr);
		DHookAddParam(s_TeleportHook, HookParamType_VectorPtr);
		DHookAddParam(s_TeleportHook, HookParamType_Bool);
	}
	s_Hooked[client] = DHookEntity(s_TeleportHook, true, client) != INVALID_HOOK_ID;
	if (!s_Hooked[client]) LogError("Cannot observe player teleports, disabling splits for client %d", client);
}

void Detect_Map()
{
	for (int client = 1; client <= MaxClients; client++)
	{
		Detect_Reset(client);
		s_BlockedThrough[client] = -1;
	}
	int entity = -1;
	while ((entity = FindEntityByClassname(entity, "trigger_teleport")) != -1)
		Detect_HookTrigger(entity);
}

public void OnEntityCreated(int entity, const char[] classname)
{
	if (StrEqual(classname, "trigger_teleport")) SDKHook(entity, SDKHook_SpawnPost, Detect_HookTrigger);
}

public void Detect_HookTrigger(int entity)
{
	if (!HasEntProp(entity, Prop_Data, "m_iHammerID") || !HasEntProp(entity, Prop_Data, "m_target")) return;
	// SpawnPost and the map-start scan can both see the same entity.
	SDKUnhook(entity, SDKHook_Touch, Detect_Touch);
	SDKUnhook(entity, SDKHook_TouchPost, Detect_TouchPost);
	SDKHook(entity, SDKHook_Touch, Detect_Touch);
	SDKHook(entity, SDKHook_TouchPost, Detect_TouchPost);
}

static bool Detect_Active(int client)
{
	return s_Hooked[client] && Split_IsTiming(client);
}

static bool Detect_Ready(int client)
{
	if (!Detect_Active(client) || GetGameTickCount() <= s_BlockedThrough[client]) return false;
	MoveType move = GetEntityMoveType(client);
	if (move != MOVETYPE_WALK && move != MOVETYPE_LADDER) return false;
	if (s_Cached[client] == 0)
	{
		int count = Split_Count(client);
		if (count < 1 || count > MAX_SPLITS) return false;
		SplitMarker mark;
		for (int i = 0; i < count; i++)
		{
			Split_Get(client, i, mark);
			s_Kind[client][i] = mark.kind;
			if (mark.kind == Split_Landing) s_Plane[client][i] = mark.xyz[2];
			if (mark.kind != Split_Gate) continue;
			s_Axis[client][i] = mark.axis;
			s_Sign[client][i] = mark.sign;
			s_Plane[client][i] = mark.xyz[mark.axis];
		}
		s_Cached[client] = count;
	}
	return Split_Next(client) < s_Cached[client];
}

public Action Movement_OnPlayerMovePre(int client, float origin[3], float velocity[3])
{
	s_Moving[client] = Detect_Ready(client);
	if (s_Moving[client]) s_From[client] = origin;
	return Plugin_Continue;
}

// Test the interpolated feet position at the gate plane. The replay audit
// allows 16 units laterally and a feet Z from 20 below to 10 above the gate.
static bool Detect_InsideGate(const SplitMarker mark, const float from[3], const float to[3])
{
	int axis = mark.axis, other = 1 - axis;
	float t = (mark.xyz[axis] - from[axis]) / (to[axis] - from[axis]);
	float side = from[other] + (to[other] - from[other]) * t;
	float z = from[2] + (to[2] - from[2]) * t;
	return Detect_Overlaps(mark, other, 2, side, z + 5.0, 16.0, 15.0);
}

public Action Movement_OnPlayerMovePost(int client, float origin[3], float velocity[3])
{
	if (!s_Moving[client]) return Plugin_Continue;
	s_Moving[client] = false;
	if (!Detect_Active(client)) return Plugin_Continue;
	// Allow fast surf and falls while rejecting a displacement unrelated to velocity.
	float limit = 32.0 + GetVectorLength(velocity) * GetTickInterval();
	if (GetVectorDistance(origin, s_From[client], true) > limit * limit) return Plugin_Continue;
	for (int i = Split_Next(client); i < s_Cached[client]; i++)
	{
		if (s_Kind[client][i] != Split_Gate) continue;
		int axis = s_Axis[client][i], sign = s_Sign[client][i];
		float plane = s_Plane[client][i];
		if ((s_From[client][axis] - plane) * sign >= 0.0 || (origin[axis] - plane) * sign < 0.0) continue;
		SplitMarker mark;
		Split_Get(client, i, mark);
		if (!Detect_InsideGate(mark, s_From[client], origin)) continue;
		Split_Hit(client, i, GOKZ_DB_TimeFloatToInt(GOKZ_GetTime(client)));
		break;
	}
	return Plugin_Continue;
}

// Test a projected rectangle against a possibly concave polygon. Either a
// polygon segment intersects the rectangle or its center is inside the patch.
bool Detect_Overlaps(const SplitMarker mark, int u, int v, float x, float y, float w, float h)
{
	bool inside = false;
	int prev = 3 * (mark.count - 1);
	for (int p = 0; p < mark.count * 3; p += 3)
	{
		float ax = mark.xyz[prev + u] - x, ay = mark.xyz[prev + v] - y;
		float bx = mark.xyz[p + u] - x, by = mark.xyz[p + v] - y;
		prev = p;
		if ((ay > 0.0) != (by > 0.0) && ax - ay * (bx - ax) / (by - ay) > 0.0) inside = !inside;
		// Separating axes are X, Y and the segment normal.
		if ((ax <= -w && bx <= -w) || (ax >= w && bx >= w)
			|| (ay <= -h && by <= -h) || (ay >= h && by >= h)) continue;
		if (FloatAbs(ax * by - ay * bx) < w * FloatAbs(by - ay) + h * FloatAbs(bx - ax)) return true;
	}
	return inside;
}

public bool Detect_IgnorePlayers(int entity, int mask)
{
	return entity < 1 || entity > MaxClients;
}

// Source can report ground contact with the feet up to two units above
// the surface. Check the actual support plane with a thin hull sweep so
// an adjacent floor inside the ground tolerance cannot score a landing.
static bool Detect_OnFloor(const float at[3], const float mins[3], const float maxs[3], float height)
{
	float from[3], to[3], bottom[3], top[3];
	from = at;
	from[2] += mins[2] + 0.25;
	to = from;
	to[2] -= 3.0;
	bottom = mins;
	top = maxs;
	bottom[2] = 0.0;
	top[2] = 0.125;
	Handle trace = TR_TraceHullFilterEx(from, to, bottom, top, MASK_PLAYERSOLID, Detect_IgnorePlayers);
	bool match = TR_DidHit(trace) && !TR_StartSolid(trace);
	if (match)
	{
		float contact[3], normal[3];
		TR_GetEndPosition(contact, trace);
		TR_GetPlaneNormal(trace, normal);
		match = normal[2] >= 0.99 && FloatAbs(contact[2] - height) <= 0.55;
	}
	delete trace;
	return match;
}

public void Movement_OnStartTouchGround(int client)
{
	if (!Detect_Ready(client)) return;
	float at[3], mins[3], maxs[3];
	Movement_GetLandingOrigin(client, at);
	GetClientMins(client, mins);
	GetClientMaxs(client, maxs);
	float x = at[0] + (mins[0] + maxs[0]) * 0.5;
	float y = at[1] + (mins[1] + maxs[1]) * 0.5;
	float w = (maxs[0] - mins[0]) * 0.5;
	float h = (maxs[1] - mins[1]) * 0.5;
	for (int i = Split_Next(client); i < s_Cached[client]; i++)
	{
		if (s_Kind[client][i] != Split_Landing) continue;
		float gap = at[2] + mins[2] - s_Plane[client][i];
		if (gap < -1.0 || gap > 2.25) continue;
		SplitMarker mark;
		Split_Get(client, i, mark);
		if (!Detect_Overlaps(mark, 0, 1, x, y, w, h) || !Detect_OnFloor(at, mins, maxs, mark.xyz[2])) continue;
		Split_Hit(client, i, GOKZ_DB_TimeFloatToInt(GOKZ_GetTime(client)));
		break;
	}
}

public MRESReturn Detect_Teleported(int client, Handle params)
{
	// Velocity-only changes are common in KZ. Only an origin breaks a sweep.
	if (DHookIsNullParam(params, 1)) return MRES_Ignored;
	s_Moving[client] = false;
	s_BlockedThrough[client] = GetGameTickCount() + 1;
	// A second positional teleport makes the trigger's effect ambiguous.
	if (s_Touch[client].moved) s_Touch[client].triggerRef = INVALID_ENT_REFERENCE;
	s_Touch[client].moved = true;
	return MRES_Ignored;
}

public Action Detect_Touch(int entity, int client)
{
	if (client < 1 || client > MaxClients || !Detect_Ready(client)) return Plugin_Continue;
	if (s_Touch[client].triggerRef != INVALID_ENT_REFERENCE && s_Touch[client].tick == GetGameTickCount())
	{
		Detect_Break(client);
		return Plugin_Continue;
	}
	int hammer = GetEntProp(entity, Prop_Data, "m_iHammerID");
	if (hammer <= 0) return Plugin_Continue;
	for (int i = Split_Next(client); i < s_Cached[client]; i++)
	{
		if (s_Kind[client][i] != Split_Teleport) continue;
		SplitMarker mark;
		Split_Get(client, i, mark);
		if (mark.hammer != hammer) continue;
		char target[128];
		GetEntPropString(entity, Prop_Data, "m_target", target, sizeof(target));
		if (!target[0] || !StrEqual(target, mark.destination)) return Plugin_Continue;
		s_Touch[client].triggerRef = EntIndexToEntRef(entity);
		s_Touch[client].index = i;
		s_Touch[client].moved = false;
		s_Touch[client].tick = GetGameTickCount();
		GetClientAbsOrigin(client, s_Touch[client].entry);
		s_Touch[client].entryMS = GOKZ_DB_TimeFloatToInt(GOKZ_GetTime(client));
		break;
	}
	return Plugin_Continue;
}

// Only accept a unique named destination at the actual arrival coordinates.
static bool Detect_Arrived(int client, const char[] target)
{
	int entity = -1, found = -1;
	char name[128];
	while ((entity = FindEntityByClassname(entity, "info_teleport_destination")) != -1)
	{
		GetEntPropString(entity, Prop_Data, "m_iName", name, sizeof(name));
		if (!StrEqual(name, target)) continue;
		if (found != -1) return false;
		found = entity;
	}
	if (found == -1) return false;
	float expected[3], actual[3];
	GetEntPropVector(found, Prop_Data, "m_vecAbsOrigin", expected);
	GetClientAbsOrigin(client, actual);
	return GetVectorDistance(expected, actual, true) < 25.0
		&& GetVectorDistance(s_Touch[client].entry, actual, true) > 25.0;
}

public void Detect_TouchPost(int entity, int client)
{
	if (client < 1 || client > MaxClients || s_Touch[client].triggerRef != EntIndexToEntRef(entity)) return;
	s_Touch[client].triggerRef = INVALID_ENT_REFERENCE;
	if (!s_Touch[client].moved || s_Touch[client].tick != GetGameTickCount() || !Detect_Active(client)) return;
	int i = s_Touch[client].index;
	if (i < Split_Next(client) || i >= Split_Count(client)) return;
	SplitMarker mark;
	Split_Get(client, i, mark);
	if (Detect_Arrived(client, mark.destination)) Split_Hit(client, i, s_Touch[client].entryMS);
}
