// A completed run outlives the player slot. Correlate with LocalDB's own insert,
// never a GOKZ.TOP upload token, the fastest row, or the most recent row.
enum struct Finish
{
	int token;
	int clientSerial;
	int mapID;
	int courseID;
	int mode;
	int style;
	int elapsed;
	int teleports;
	int attempt;
	char player[32];
	char layout[37];
	char guid[45];
	char watermark[24];
	char payload[PAYLOAD_SIZE];
}
static ArrayList sFinishes;
static int sToken;

void Records_Init()
{
	sFinishes = new ArrayList(sizeof(Finish));
}

static int Records_Find(int token)
{
	for (int i = 0; i < sFinishes.Length; i++)
		if (sFinishes.Get(i, Finish::token) == token) return i;
	return -1;
}

static bool Records_Guid(int client, char id[45])
{
	return GetFeatureStatus(FeatureType_Native, "GOKZ_DB_GetRunGUID") == FeatureStatus_Available
		&& GOKZ_DB_GetRunGUID(client, id) == 36 && Split_UUID(id);
}

void Records_Begin(int client)
{
	gRun[client].guid[0] = '\0';
	gRun[client].watermark[0] = '\0';
	if (gPg)
	{
		Records_Guid(client, gRun[client].guid);
		return;
	}
	// Capture a lower bound while timing starts. Official TimeID is unsigned
	// on MySQL, so carry it as decimal text rather than a signed SourcePawn cell.
	DataPack ctx = new DataPack();
	ctx.WriteCell(GetClientSerial(client));
	ctx.WriteCell(gRun[client].serial);
	gDB.Query(Records_Watermark, "SELECT COALESCE(MAX(TimeID),0) FROM Times", ctx);
}

public void Records_Watermark(Database db, DBResultSet rows, const char[] error, DataPack ctx)
{
	ctx.Reset();
	int client = GetClientFromSerial(ctx.ReadCell());
	int run = ctx.ReadCell();
	delete ctx;
	if (!client || !gRun[client].active || gRun[client].serial != run) return;
	if (rows == null || !rows.FetchRow())
	{
		LogError("Cannot establish Times lower bound: %s", error);
		return;
	}
	rows.FetchString(0, gRun[client].watermark, sizeof(gRun[].watermark));
}

// Both LocalDB and the direct upload use this exact snapshot. The enclosing
// record already supplies the finish, so only intermediate arrivals go here.
void Records_Encode(int client, char[] payload, int size)
{
	int slot = gRun[client].slot;
	int len = strcopy(payload, size, "{\"schema_version\":1,\"arrival_ms\":{");
	for (int i = 0; i < gCount[slot]; i++)
	{
		char value[16] = "null";
		if (gRun[client].arrival[i] != SPLIT_MISSING)
			IntToString(gRun[client].arrival[i], value, sizeof(value));
		len += FormatEx(payload[len], size - len, "%s\"%s\":%s",
			i ? "," : "", gMarks[slot][i].key, value);
	}
	StrCat(payload, size, "}}");
}

void Records_End(int client, int ms, int teleports)
{
	Finish item;
	if (!Split_PlayerID(client, item.player, sizeof(item.player))) return;
	if (gPg)
	{
		if (!Records_Guid(client, item.guid) || !StrEqual(item.guid, gRun[client].guid))
		{
			LogError("Run UUID unavailable or changed, leaving record unmodified");
			return;
		}
	}
	else
	{
		if (!gRun[client].watermark[0])
		{
			LogError("Missing Times lower bound, leaving record unmodified");
			return;
		}
		strcopy(item.watermark, sizeof(item.watermark), gRun[client].watermark);
	}
	item.token = ++sToken;
	item.clientSerial = GetClientSerial(client);
	item.courseID = gCourseID;
	item.mapID = GOKZ_DB_GetCurrentMapID();
	item.mode = gRun[client].mode;
	item.style = gRun[client].style;
	item.elapsed = ms;
	item.teleports = teleports;
	int slot = gRun[client].slot;
	strcopy(item.layout, sizeof(item.layout), gLayoutId[slot]);
	Records_Encode(client, item.payload, sizeof(item.payload));
	sFinishes.PushArray(item, sizeof(item));
	CreateTimer(30.0, Records_Expire, item.token);
	// AXE can omit its notification after a map change or disconnect. Its UUID
	// lets us retry independently, even if LocalDB schedules the insert later.
	if (gPg) RequestFrame(Records_WriteUUID, item.token);
}

public Action Records_Expire(Handle timer, int token)
{
	int index = Records_Find(token);
	if (index != -1)
	{
		LogError("Split save expired before an unambiguous LocalDB finish was confirmed");
		sFinishes.Erase(index);
	}
	return Plugin_Stop;
}

public Action Records_Retry(Handle timer, int token)
{
	Records_WriteUUID(token);
	return Plugin_Stop;
}

public void Records_WriteUUID(int token)
{
	int index = Records_Find(token);
	if (index < 0 || !gPg || gDB == null) return;
	Finish item;
	sFinishes.GetArray(index, item, sizeof(item));
	sFinishes.Set(index, item.attempt + 1, Finish::attempt);
	char query[PAYLOAD_SIZE + 768];
	// Payload keys are limited to alphanumerics and underscores by Layout_Marker.
	FormatEx(query, sizeof(query), "UPDATE gokz.record SET course_split_id='%s',split_times='%s'::jsonb \
		WHERE id='%s' AND steamid64=%s AND map_course_id=%d AND mode=%d AND style=%d AND run_time_ms=%d \
		AND teleports=%d AND course_split_id IS NULL AND split_times IS NULL RETURNING id",
		item.layout, item.payload, item.guid, item.player, item.courseID, item.mode, item.style, item.elapsed, item.teleports);
	gDB.Query(Records_Saved, query, token);
}

static void Records_StockFilter(const Finish item, char[] filter, int size)
{
	FormatEx(filter, size, "SteamID32=%s AND MapCourseID=%d AND Mode=%d AND Style=%d AND RunTime=%d AND Teleports=%d AND TimeID>%s",
		item.player, item.courseID, item.mode, item.style, item.elapsed, item.teleports, item.watermark);
}

// The stock eight-parameter forward has no TimeID. Ignore AXE's extra argument
// when compiled with the stock header. PostgreSQL always uses the UUID path.
#if defined GOKZ_DB_TIME_GUID_MAX
public void GOKZ_DB_OnTimeInserted(int client, int steamID, int mapID, int course, int mode, int style, int runTimeMS, int teleportsUsed, const char[] guid)
#else
public void GOKZ_DB_OnTimeInserted(int client, int steamID, int mapID, int course, int mode, int style, int runTimeMS, int teleportsUsed)
#endif
{
	if (gPg || gDB == null || course || client <= 0 || !IsClientConnected(client)) return;
	int serial = GetClientSerial(client);
	char steam[32];
	FormatEx(steam, sizeof(steam), "%u", steamID);
	int match = -1;
	Finish item;
	for (int i = 0; i < sFinishes.Length; i++)
	{
		if (sFinishes.Get(i, Finish::clientSerial) != serial) continue;
		sFinishes.GetArray(i, item, sizeof(item));
		if (item.guid[0] || !StrEqual(item.player, steam) || item.mapID != mapID || item.mode != mode
			|| item.style != style || item.elapsed != runTimeMS || item.teleports != teleportsUsed) continue;
		if (match != -1)
		{
			LogError("Ambiguous pending LocalDB finishes, skipping split attachment");
			return;
		}
		match = i;
	}
	if (match == -1) return;
	sFinishes.GetArray(match, item, sizeof(item));
	if (item.attempt) return;
	sFinishes.Set(match, 1, Finish::attempt);
	char filter[512], sql[640];
	Records_StockFilter(item, filter, sizeof(filter));
	FormatEx(sql, sizeof(sql), "SELECT TimeID FROM Times WHERE %s LIMIT 2", filter);
	gDB.Query(Records_ResolveTime, sql, item.token);
}

public void Records_ResolveTime(Database db, DBResultSet rows, const char[] error, int token)
{
	int index = Records_Find(token);
	if (index < 0) return;
	if (rows == null || rows.RowCount != 1 || !rows.FetchRow())
	{
		LogError("Expected exactly one new Times row, skipping split attachment (%s)", error);
		sFinishes.Erase(index);
		return;
	}
	Finish item;
	sFinishes.GetArray(index, item, sizeof(item));
	char id[24], filter[512], sql[PAYLOAD_SIZE + 768];
	rows.FetchString(0, id, sizeof(id));
	Records_StockFilter(item, filter, sizeof(filter));
	FormatEx(sql, sizeof(sql), "UPDATE Times SET course_split_id='%s', split_times=%s'%s'%s \
		WHERE TimeID=%s AND %s AND course_split_id IS NULL AND split_times IS NULL",
		item.layout, gSQLiteBinary ? "jsonb(" : "", item.payload, gSQLiteBinary ? ")" : "", id, filter);
	db.Query(Records_Saved, sql, token);
}

public void Records_Saved(Database db, DBResultSet rows, const char[] error, int token)
{
	int index = Records_Find(token);
	if (index < 0) return;
	Finish item;
	sFinishes.GetArray(index, item, sizeof(item));
	if (rows == null)
		LogError("Cannot attach split data to the completed run: %s", error);
	else if (item.guid[0] ? !rows.FetchRow() : rows.AffectedRows != 1)
	{
		if (item.guid[0] && item.attempt < 6)
		{
			CreateTimer(0.25 * float(item.attempt), Records_Retry, token);
			return;
		}
		LogError("LocalDB record missing or already annotated, leaving it unchanged");
	}
	sFinishes.Erase(index);
	PB_Refresh(item.clientSerial);
}
