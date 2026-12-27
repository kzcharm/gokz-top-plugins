// Compare both clocks to one actual local best. A row without splits still
// wins the PB lookup. Never substitute a slower run or a best-of-sections time.
enum struct Reference
{
	int at[MAX_SPLITS + 1];
	bool adjacent[MAX_SPLITS + 1];
}
static Reference sBest[MAXPLAYERS + 1];
static Reference sPinned[MAXPLAYERS + 1];
static int sRequest[MAXPLAYERS + 1], sMode[MAXPLAYERS + 1], sStyle[MAXPLAYERS + 1];
static bool sReady[MAXPLAYERS + 1];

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
	char steam[32];
	if (slot == -1 || !Split_PlayerID(client, steam, sizeof(steam))) return;
	int style = GOKZ_GetCoreOption(client, Option_Style);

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

// Match stable keys and boundary versions, including adjacency. Inserting a
// new marker between A and B changes the section ending at B but not B's arrival.
static void PB_Match(int slot, Reference ref, JSON_Object arrivals, JSON_Object old)
{
	int count = gCount[slot];
	int previous = -1;
	int length = old == null ? count : old.Length;
	for (int i = 0; i < count; i++)
	{
		int matched = -2;
		if (old == null) matched = i;
		else
		{
			for (int j = 0; j < length; j++)
			{
				JSON_Object marker = old.GetObjectIndexed(j);
				if (marker == null || marker.GetInt("version") != gMarks[slot][i].version) continue;
				char key[32];
				marker.GetString("key", key, sizeof(key));
				if (StrEqual(key, gMarks[slot][i].key))
				{
					matched = j;
					break;
				}
			}
		}
		if (matched >= 0 && arrivals.GetKeyType(gMarks[slot][i].key) == Type_Int)
		{
			int ms = arrivals.GetInt(gMarks[slot][i].key);
			if (ms >= 0 && ms <= ref.at[count]) ref.at[i] = ms;
			ref.adjacent[i] = previous + 1 == matched;
		}
		previous = matched;
	}
	ref.adjacent[count] = previous + 1 == length;
}

static void PB_Read(int slot, DBResultSet rows, Reference ref)
{
	PB_Empty(ref);
	if (!rows.FetchRow() || rows.IsFieldNull(1) || rows.IsFieldNull(2)) return;
	char id[37], payload[PAYLOAD_SIZE];
	rows.FetchString(2, id, sizeof(id));
	if (rows.FetchString(1, payload, sizeof(payload)) >= sizeof(payload) - 1) return;
	JSON_Object document = json_decode(payload);
	if (document == null) return;
	JSON_Object arrivals = document.GetObject("arrival_ms");
	if (arrivals != null && document.GetInt("schema_version") == 1)
	{
		ref.at[gCount[slot]] = rows.FetchInt(0);
		if (StrEqual(id, gLayoutId[slot], false)) PB_Match(slot, ref, arrivals, null);
		else
		{
			static char text[65536];
			rows.FetchString(3, text, sizeof(text));
			JSON_Object layout = json_decode(text);
			if (layout != null)
			{
				JSON_Object markers = layout.GetObject("markers");
				if (layout.GetInt("schema_version") == 1 && markers != null && markers.IsArray)
					PB_Match(slot, ref, arrivals, markers);
				layout.Cleanup();
				delete layout;
			}
		}
	}
	document.Cleanup();
	delete document;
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
		LogError("Local split PB lookup failed: %s", error);
		return;
	}
	PB_Read(slot, rows, sBest[client]);
	sMode[client] = mode;
	sStyle[client] = style;
	sReady[client] = true;
	// A runner can restart while the preceding record is being annotated.
	// Accept that PB refresh until the first split, then freeze both clocks.
	if (gRun[client].active && gRun[client].next == 0
		&& mode == gRun[client].mode && style == gRun[client].style) PB_Pin(client);
}

bool PB_Pin(int client)
{
	bool ready = sReady[client] && sMode[client] == gRun[client].mode && sStyle[client] == gRun[client].style;
	if (ready) sPinned[client] = sBest[client];
	else PB_Empty(sPinned[client]);
	return ready;
}

void PB_Begin(int client)
{
	if (!PB_Pin(client)) PB_Load(client);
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
