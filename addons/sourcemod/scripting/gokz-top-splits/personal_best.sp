// Compare both clocks to one actual PB. A site PB without splits still wins
// over LocalDB. Never substitute a slower run or a best-of-sections time.
enum struct Reference
{
	int at[MAX_SPLITS + 1];
	bool adjacent[MAX_SPLITS + 1];
}
static Reference sBest[MAXPLAYERS + 1];
static Reference sPinned[MAXPLAYERS + 1];
static int sRequest[MAXPLAYERS + 1], sMode[MAXPLAYERS + 1], sStyle[MAXPLAYERS + 1];
static bool sReady[MAXPLAYERS + 1];

enum struct SitePB
{
	int token;
	int serial;
	int epoch;
	int mode;
	float retryAt;
	bool hasRecord;
}
static SitePB sWeb[MAXPLAYERS + 1];
static Reference sRemote[MAXPLAYERS + 1];
static int sPBSequence;
static const char sPBModes[][] = {"VNL", "SKZ", "KZT", "NKZ"};

static void PB_ClearSite(int client)
{
	sWeb[client].token = 0;
	sWeb[client].retryAt = 0.0;
	sWeb[client].hasRecord = false;
}

static void PB_Empty(Reference ref)
{
	for (int i = 0; i <= MAX_SPLITS; i++)
	{
		ref.at[i] = SPLIT_MISSING;
		ref.adjacent[i] = false;
	}
}

void PB_Clear(int client)
{
	sRequest[client]++;
	sReady[client] = false;
	PB_ClearSite(client);
}

public void PB_Refresh(int serial)
{
	int client = GetClientFromSerial(serial);
	if (client) PB_Load(client);
}

bool Split_PlayerID(int client, char[] steam, int size)
{
	if (gPg) return GetClientAuthId(client, AuthId_SteamID64, steam, size);
	int account = GetSteamAccountID(client);
	if (!account) return false;
	FormatEx(steam, size, "%u", account);
	return true;
}

void PB_Load(int client)
{
	if (!gCourseID || gDB == null || !IsClientInGame(client) || IsFakeClient(client) || !IsClientAuthorized(client)) return;
	int mode = GOKZ_GetCoreOption(client, Option_Mode);
	int slot = Layout_For(mode);
	if (slot == -1) return;
	int style = GOKZ_GetCoreOption(client, Option_Style);
	if (style == 0) PB_LoadSite(client, mode);
	char steam[32];
	if (!Split_PlayerID(client, steam, sizeof(steam))) return;

	// Choose the fastest run regardless of teleports, then check its layout.
	char sql[1536];
	FormatEx(sql, sizeof(sql),
		"SELECT r.elapsed, %s, s.id, %s FROM (SELECT %s AS elapsed, course_split_id, split_times \
		FROM %s WHERE %s=%s AND %s=%d AND mode=%d AND style=%d ORDER BY %s LIMIT 1) r \
		LEFT JOIN %s s ON s.id=r.course_split_id AND s.map_course_id=%d AND s.bsp_sha256='%s' AND s.timing_version=%d",
		gSQLiteBinary ? "json(r.split_times)" : "r.split_times",
		gSQLiteBinary ? "json(s.definition)" : "s.definition",
		gPg ? "run_time_ms" : "RunTime", gPg ? "gokz.record" : "Times", gPg ? "steamid64" : "SteamID32",
		steam, gPg ? "map_course_id" : "MapCourseID", gCourseID, mode, style,
		gPg ? "run_time_ms,id" : "RunTime,TimeID", gPg ? "gokz.course_split" : "course_split",
		gCourseID, gBspHash, gTiming[slot]);
	DataPack ctx = new DataPack();
	ctx.WriteCell(GetClientSerial(client));
	ctx.WriteCell(++sRequest[client]);
	ctx.WriteCell(mode);
	ctx.WriteCell(style);
	gDB.Query(PB_Fetched, sql, ctx);
}

// sm-json represents JSON null separately from a missing key. Only read an
// object handle after checking the type, including for historical layouts.
static JSON_Object PB_Field(JSON_Object obj, const char[] key, bool array = false)
{
	if (obj == null || obj.IsArray || obj.GetKeyType(key) != Type_Object) return null;
	JSON_Object value = obj.GetObject(key);
	return value != null && value.IsArray == array ? value : null;
}

static JSON_Object PB_V1(JSON_Object obj, const char[] key, bool array = false)
{
	if (obj == null || obj.IsArray || obj.GetKeyType("schema_version") != Type_Int
		|| obj.GetInt("schema_version") != 1) return null;
	return PB_Field(obj, key, array);
}

static bool PB_String(JSON_Object obj, const char[] key, char[] text, int size)
{
	if (obj.GetKeyType(key) != Type_String || obj.GetKeyLength(key) >= size) return false;
	return obj.GetString(key, text, size) && text[0] != '\0';
}

// Match stable keys and boundary versions, including adjacency. Inserting a
// new marker between A and B changes the section ending at B but not B's arrival.
static void PB_Match(int slot, Reference ref, JSON_Object arrivals, JSON_Object old)
{
	int count = gCount[slot];
	int previous = -1;
	int length = old == null ? count : old.Length;
	if (length < 0 || length > MAX_SPLITS) return;
	char keys[MAX_SPLITS][32];
	int versions[MAX_SPLITS];
	// Validate against the original route before matching any compatible
	// boundaries. A broken clock must not produce partial, misleading deltas.
	int last = -1;
	for (int j = 0; j < length; j++)
	{
		if (old == null) strcopy(keys[j], sizeof(keys[]), gMarks[slot][j].key);
		else
		{
			if (old.GetKeyTypeIndexed(j) != Type_Object) return;
			JSON_Object marker = old.GetObjectIndexed(j);
			if (marker == null || marker.IsArray || !PB_String(marker, "key", keys[j], sizeof(keys[]))
				|| marker.GetKeyType("version") != Type_Int) return;
			versions[j] = marker.GetInt("version");
			if (versions[j] < 1) return;
			for (int k = 0; k < j; k++)
				if (StrEqual(keys[k], keys[j])) return;
		}
		JSON_CELL_TYPE type = arrivals.GetKeyType(keys[j]);
		if (type == Type_Null) continue;
		if (type != Type_Int) return;
		int value = arrivals.GetInt(keys[j]);
		if (value <= last || value > ref.at[count]) return;
		last = value;
	}
	for (int i = 0; i < count; i++)
	{
		int matched = -2;
		if (old == null) matched = i;
		else
		{
			for (int j = 0; j < length; j++)
			{
				if (versions[j] == gMarks[slot][i].version && StrEqual(keys[j], gMarks[slot][i].key))
				{
					matched = j;
					break;
				}
			}
		}
		if (matched >= 0 && arrivals.GetKeyType(gMarks[slot][i].key) == Type_Int)
		{
			ref.at[i] = arrivals.GetInt(gMarks[slot][i].key);
			ref.adjacent[i] = previous + 1 == matched;
		}
		previous = matched;
	}
	ref.adjacent[count] = previous + 1 == length;
}

static void PB_Read(int slot, DBResultSet rows, Reference ref)
{
	PB_Empty(ref);
	if (!rows.FetchRow()) return;
	ref.at[gCount[slot]] = rows.FetchInt(0);
	if (rows.IsFieldNull(1) || rows.IsFieldNull(2)) return;
	char id[37], payload[PAYLOAD_SIZE];
	rows.FetchString(2, id, sizeof(id));
	if (rows.FetchString(1, payload, sizeof(payload)) >= sizeof(payload) - 1) return;
	JSON_Object document = json_decode(payload);
	if (document == null) return;
	JSON_Object arrivals = PB_V1(document, "arrival_ms");
	if (arrivals != null)
	{
		if (StrEqual(id, gLayoutId[slot], false)) PB_Match(slot, ref, arrivals, null);
		else if (!rows.IsFieldNull(3))
		{
			static char text[65536];
			rows.FetchString(3, text, sizeof(text));
			JSON_Object layout = json_decode(text);
			if (layout != null)
			{
				JSON_Object markers = PB_V1(layout, "markers", true);
				if (markers != null) PB_Match(slot, ref, arrivals, markers);
				layout.Cleanup();
				delete layout;
			}
		}
	}
	document.Cleanup();
	delete document;
}

// KZT and NKZ share a website leaderboard. Their physical layouts can still
// differ, so use the actual mode for the request and compare boundary versions.
static bool PB_SameBoard(int a, int b)
{
	return a == b || (a == 2 && b == 3) || (a == 3 && b == 2);
}

static void PB_SiteSections(int mode, int slot, JSON_Object root, Reference ref)
{
	JSON_Object layout = PB_Field(root, "layout");
	JSON_Object arrivals = PB_V1(PB_Field(root, "split_times"), "arrival_ms");
	if (layout == null || arrivals == null) return;
	char id[37], related[37], map[PLATFORM_MAX_PATH], hash[65];
	if (!PB_String(root, "course_split_id", related, sizeof(related))
		|| !PB_String(layout, "id", id, sizeof(id)) || !Split_UUID(id) || !StrEqual(id, related, false)
		|| !PB_String(layout, "map", map, sizeof(map)) || !StrEqual(map, gSiteMap, false)
		|| !PB_String(layout, "bsp_sha256", hash, sizeof(hash)) || !StrEqual(hash, gBspHash, false)
		|| layout.GetKeyType("course") != Type_Int || layout.GetInt("course") != 0
		|| layout.GetKeyType("revision") != Type_Int || layout.GetInt("revision") < 1
		|| layout.GetKeyType("is_enabled") != Type_Bool || !layout.GetBool("is_enabled")
		|| layout.GetKeyType("timing_version") != Type_Int || layout.GetInt("timing_version") != gTiming[slot]
		|| layout.GetKeyType("mode") != Type_Int) return;
	int scope = layout.GetInt("mode");
	if (scope != -1 && !PB_SameBoard(scope, mode)) return;
	JSON_Object markers = PB_V1(PB_Field(layout, "definition"), "markers", true);
	if (markers != null) PB_Match(slot, ref, arrivals, markers);
}

bool PB_ReadSite(int mode, int slot, JSON_Object root, Reference ref)
{
	PB_Empty(ref);
	if (root == null || root.IsArray) return false;
	if (root.GetKeyType("time_ms") == Type_Null && root.GetKeyType("record_uuid") == Type_Null)
		return true; // Valid empty response. Cache the miss as well.
	char uuid[37], board[4];
	if (root.GetKeyType("time_ms") != Type_Int || root.GetInt("time_ms") <= 0
		|| !PB_String(root, "record_uuid", uuid, sizeof(uuid)) || !Split_UUID(uuid)
		|| !PB_String(root, "mode", board, sizeof(board))) return false;
	for (int i = 0; i < sizeof(sPBModes); i++)
	{
		if (!StrEqual(board, sPBModes[i]) || !PB_SameBoard(i, mode)) continue;
		ref.at[gCount[slot]] = root.GetInt("time_ms");
		PB_SiteSections(mode, slot, root, ref);
		return true;
	}
	return false;
}

static bool PB_CurrentSite(int client, int mode)
{
	return sWeb[client].epoch == gSiteEpoch && sWeb[client].mode == mode
		&& sWeb[client].serial == GetClientSerial(client);
}

// Keep only a generation number in the HTTP queue. There is no owned handle
// to leak if the optional provider unloads before dispatching its callback.
static void PB_LoadSite(int client, int mode)
{
	if (!Site_Ready() || mode < 0 || mode >= sizeof(sPBModes) || !IsClientAuthorized(client)) return;
	if (!PB_CurrentSite(client, mode)) PB_ClearSite(client);
	if (sWeb[client].token || GetEngineTime() < sWeb[client].retryAt) return;
	char steam[32], path[768];
	if (!GetClientAuthId(client, AuthId_SteamID64, steam, sizeof(steam))) return;
	int length = FormatEx(path, sizeof(path), "/v1/splits/pb?map_name=%s&stage=0&mode=%s&steamid64=%s",
		gSiteEncoded, sPBModes[mode], steam);
	if (length >= sizeof(path) - 1) return;
	sWeb[client].serial = GetClientSerial(client);
	sWeb[client].epoch = gSiteEpoch;
	sWeb[client].mode = mode;
	if (++sPBSequence == 0) ++sPBSequence;
	sWeb[client].token = sPBSequence;
	if (!GOKZTop_ReadStats(path, PB_SiteFetched, sPBSequence, true))
		PB_SiteFetched("", 0, sPBSequence);
}

public void PB_SiteFetched(const char[] body, int status, any token)
{
	int client = 1;
	while (client <= MaxClients && sWeb[client].token != token) client++;
	if (!token || client > MaxClients) return;
	sWeb[client].token = 0;
	if (!IsClientInGame(client) || !Site_Ready()) return;
	int mode = GOKZ_GetCoreOption(client, Option_Mode);
	int slot = Layout_For(mode);
	if (slot < 0 || !PB_CurrentSite(client, mode) || GOKZ_GetCoreOption(client, Option_Style) != 0) return;

	JSON_Object root = status == 200 ? json_decode(body) : null;
	bool valid = PB_ReadSite(mode, slot, root, sRemote[client]);
	if (root != null) root.Cleanup();
	delete root;
	sWeb[client].hasRecord = valid && sRemote[client].at[gCount[slot]] != SPLIT_MISSING;
	sWeb[client].retryAt = GetEngineTime() + (valid ? 120.0 : 10.0);
	PB_UpdatePin(client);
}

void PB_SiteChanged()
{
	for (int client = 1; client <= MaxClients; client++)
	{
		PB_ClearSite(client);
		if (!IsClientInGame(client) || IsFakeClient(client)) continue;
		PB_UpdatePin(client);
		int mode = GOKZ_GetCoreOption(client, Option_Mode);
		if (Layout_For(mode) >= 0 && GOKZ_GetCoreOption(client, Option_Style) == 0)
			PB_LoadSite(client, mode);
	}
}

public void GOKZTop_OnRecordAccepted(const char[] apiBaseURL, const char[] steamID64, const char[] mapName,
	int course, int mode, float runTime, int teleports, const char[] recordUUID)
{
	if (course || !gCourseID || !Site_SameEndpoint(apiBaseURL)) return;
	char current[PLATFORM_MAX_PATH], steam[32];
	GetCurrentMap(current, sizeof(current));
	if (!StrEqual(mapName, current, false) && !StrEqual(mapName, gSiteMap, false)) return;
	for (int client = 1; client <= MaxClients; client++)
	{
		if (!IsClientInGame(client) || IsFakeClient(client) || !IsClientAuthorized(client)
			|| !GetClientAuthId(client, AuthId_SteamID64, steam, sizeof(steam)) || !StrEqual(steam, steamID64)) continue;
		int active = GOKZ_GetCoreOption(client, Option_Mode);
		if (!PB_SameBoard(active, mode) || Layout_For(active) < 0 || GOKZ_GetCoreOption(client, Option_Style) != 0) return;
		// The outstanding request may have read the leaderboard before commit.
		PB_ClearSite(client);
		PB_UpdatePin(client);
		PB_LoadSite(client, active);
		return;
	}
}

public void PB_Fetched(Database db, DBResultSet rows, const char[] error, DataPack ctx)
{
	ctx.Reset();
	int client = GetClientFromSerial(ctx.ReadCell());
	int request = ctx.ReadCell();
	int mode = ctx.ReadCell();
	int style = ctx.ReadCell();
	delete ctx;
	int slot = Layout_For(mode);
	if (!client || slot < 0 || request != sRequest[client]) return;

	if (rows == null)
	{
		sReady[client] = false;
		PB_UpdatePin(client);
		LogError("Local split PB lookup failed: %s", error);
		return;
	}
	PB_Read(slot, rows, sBest[client]);
	sMode[client] = mode;
	sStyle[client] = style;
	sReady[client] = true;
	PB_UpdatePin(client);
}

// The previous finish may be accepted while a new attempt is underway.
// Refresh both clocks together until the first timed marker, then freeze them.
static void PB_UpdatePin(int client)
{
	if (gRun[client].active && gRun[client].next == 0) PB_Pin(client);
}

bool PB_Pin(int client)
{
	bool ready = sReady[client] && sMode[client] == gRun[client].mode && sStyle[client] == gRun[client].style;
	if (gRun[client].style == 0 && sWeb[client].hasRecord && PB_CurrentSite(client, gRun[client].mode))
		sPinned[client] = sRemote[client];
	else if (ready) sPinned[client] = sBest[client];
	else PB_Empty(sPinned[client]);
	return ready;
}

void PB_Begin(int client)
{
	if (!PB_Pin(client)) PB_Load(client);
	else if (gRun[client].style == 0) PB_LoadSite(client, gRun[client].mode);
}

void PB_Show(int client, int index, int ms)
{
	int start = index == 0 ? 0 : gRun[client].arrival[index - 1];
	int baseline = sPinned[client].at[index];
	int before = index == 0 ? 0 : sPinned[client].at[index - 1];
	int duration = start == SPLIT_MISSING ? SPLIT_MISSING : ms - start;
	int delta = SPLIT_MISSING;
	int totalDelta = baseline == SPLIT_MISSING ? SPLIT_MISSING : ms - baseline;
	if (duration != SPLIT_MISSING && baseline != SPLIT_MISSING && before != SPLIT_MISSING
		&& sPinned[client].adjacent[index] && baseline >= before)
		delta = duration - (baseline - before);
	Split_Display(client, index + 1, Split_Count(client) + 1, duration, delta, ms, totalDelta);
}
