// Public v1 reads use the optional GOKZ.TOP core HTTP scheduler. A server
// running only GOKZ and LocalDB can still load exported, offline definitions.
enum struct PublishedLayout
{
	char id[37];
	int revision;
	int timing;
	bool enabled;
	char definition[32768];
}
PublishedLayout gPublished[MODE_COUNT + 1];
char gSiteMap[PLATFORM_MAX_PATH], gSiteEncoded[PLATFORM_MAX_PATH * 3];
int gSiteEpoch, gSiteBytes;
bool gSiteWaiting;
static char sLocalHash[65], sSelectedHash[65];
static bool sCoreAvailable;

bool Site_Ready()
{
	return sCoreAvailable && gMapStarted && gSiteMap[0] && gSiteBytes > 0
		&& GetFeatureStatus(FeatureType_Native, "GOKZTop_ReadStats") == FeatureStatus_Available;
}

bool Site_SameEndpoint(const char[] baseURL)
{
	if (!Site_Ready() || GetFeatureStatus(FeatureType_Native, "GOKZTop_GetHTTPConfig") != FeatureStatus_Available)
		return false;
	char current[512], unused[1];
	GOKZTop_GetHTTPConfig(current, sizeof(current), unused, sizeof(unused));
	return StrEqual(current, baseURL);
}

static void Site_ResetRows()
{
	for (int i = 0; i <= MODE_COUNT; i++) gPublished[i].id[0] = '\0';
	sSelectedHash[0] = '\0';
}

void Site_Stop()
{
	gSiteEpoch++;
	gSiteWaiting = false;
	Site_ResetRows();
}

static void Site_Begin()
{
	Site_Stop();
	gSiteWaiting = Site_Ready();
	// Core clears reads during OnMapStart. Queue after every listener ran.
	if (gSiteWaiting) RequestFrame(Site_Request, gSiteEpoch);
}

void Site_Start()
{
	sCoreAvailable = LibraryExists("gokz-top-core");
	strcopy(sLocalHash, sizeof(sLocalHash), gBspHash);
	GetCurrentMapDisplayName(gSiteMap, sizeof(gSiteMap));
	static const char hex[] = "0123456789ABCDEF";
	int pos;
	for (int i = 0; gSiteMap[i]; i++)
	{
		int c = gSiteMap[i] & 255;
		if (IsCharAlpha(c) || IsCharNumeric(c) || c == '-' || c == '_' || c == '.' || c == '~')
			gSiteEncoded[pos++] = c;
		else
		{
			gSiteEncoded[pos++] = '%';
			gSiteEncoded[pos++] = hex[c >> 4];
			gSiteEncoded[pos++] = hex[c & 15];
		}
	}
	gSiteEncoded[pos] = '\0';
	Site_Begin();
}

public void GOKZTop_OnEndpointChanged()
{
	if (!gMapStarted) return;
	Site_Begin();
	PB_SiteChanged();
}

public void OnLibraryAdded(const char[] name)
{
	if (!StrEqual(name, "gokz-top-core") || sCoreAvailable) return;
	sCoreAvailable = true;
	if (gMapStarted) GOKZTop_OnEndpointChanged();
}

public void OnLibraryRemoved(const char[] name)
{
	if (!StrEqual(name, "gokz-top-core")) return;
	sCoreAvailable = false;
	if (!gMapStarted) return;
	bool resume = gSiteWaiting;
	Site_Stop();
	if (resume && !gCourseID) SplitDB_Map();
	PB_SiteChanged();
}

public void Site_Request(int epoch)
{
	if (epoch != gSiteEpoch || !gSiteWaiting) return;
	char path[768];
	int len = FormatEx(path, sizeof(path), "/v1/splits/layouts?map_name=%s%s%s", gSiteEncoded,
		sLocalHash[0] ? "&bsp_sha256=" : "", sLocalHash);
	if (len < sizeof(path) - 1 && Site_Ready() && GOKZTop_ReadStats(path, Site_Response, epoch, true))
	{
		// An unavailable service must not hold up local split timing.
		CreateTimer(3.0, Site_Timeout, epoch, TIMER_FLAG_NO_MAPCHANGE);
		return;
	}
	Site_Fallback();
}

static void Site_Fallback()
{
	if (!gSiteWaiting) return;
	gSiteWaiting = false;
	if (!gCourseID) SplitDB_Map();
}

public Action Site_Timeout(Handle timer, int epoch)
{
	if (epoch == gSiteEpoch) Site_Fallback();
	return Plugin_Stop;
}

// A map can have multiple BSP revisions. Prefer the locally hashed BSP.
// Without a manifest, accept only one distinct SHA-256 matching local size.
static bool Site_Candidate(JSON_Object row, const char[] expected, char hash[65])
{
	if (row == null || row.IsArray || row.GetKeyType("course") != Type_Int || row.GetInt("course") != 0
		|| row.GetKeyType("mode") != Type_Int || row.GetInt("mode") < -1 || row.GetInt("mode") >= MODE_COUNT
		|| row.GetKeyType("map") != Type_String || row.GetKeyLength("map") >= sizeof(gSiteMap)
		|| row.GetKeyType("bsp_sha256") != Type_String || row.GetKeyLength("bsp_sha256") != 64) return false;
	char name[PLATFORM_MAX_PATH];
	row.GetString("map", name, sizeof(name));
	row.GetString("bsp_sha256", hash, 65);
	if (!StrEqual(name, gSiteMap, false) || !SplitDB_Hex(hash, 64)) return false;
	if (row.GetKeyType("bsp_size") == Type_Int && row.GetInt("bsp_size") != gSiteBytes) return false;
	if (expected[0]) return StrEqual(expected, hash, false);
	return row.GetKeyType("bsp_size") == Type_Int;
}

bool Site_Decode(JSON_Object root, const char[] expected)
{
	Site_ResetRows();
	if (root == null || root.GetKeyType("data") != Type_Object) return false;
	JSON_Object rows = root.GetObject("data");
	if (rows == null || !rows.IsArray) return false;
	for (int i = 0; i < rows.Length; i++)
	{
		if (rows.GetKeyTypeIndexed(i) != Type_Object) return false;
		JSON_Object row = rows.GetObjectIndexed(i);
		char hash[65];
		if (!Site_Candidate(row, expected, hash)) continue;
		if (sSelectedHash[0] && !StrEqual(sSelectedHash, hash, false)) return false;
		strcopy(sSelectedHash, sizeof(sSelectedHash), hash);
		int slot = row.GetInt("mode") + 1;
		if (gPublished[slot].id[0] || row.GetKeyType("id") != Type_String || row.GetKeyLength("id") != 36
			|| row.GetKeyType("revision") != Type_Int || row.GetInt("revision") < 1
			|| row.GetKeyType("timing_version") != Type_Int || row.GetInt("timing_version") < 1
			|| row.GetKeyType("is_enabled") != Type_Bool) return false;
		row.GetString("id", gPublished[slot].id, sizeof(gPublished[].id));
		if (!Split_UUID(gPublished[slot].id)) return false;
		for (int j = 0; j <= MODE_COUNT; j++)
			if (j != slot && StrEqual(gPublished[j].id, gPublished[slot].id, false)) return false;
		gPublished[slot].revision = row.GetInt("revision");
		gPublished[slot].timing = row.GetInt("timing_version");
		gPublished[slot].enabled = row.GetBool("is_enabled");
		JSON_Object definition = row.GetKeyType("definition") == Type_Object ? row.GetObject("definition") : null;
		if (!Layout_Parse(-1, definition))
		{
			// A withdrawn layout may contain just the revision and disabled flag.
			if (gPublished[slot].enabled) return false;
			strcopy(gPublished[slot].definition, sizeof(gPublished[].definition),
				"{\"schema_version\":1,\"is_unordered\":false,\"markers\":[]}");
			continue;
		}
		json_encode(definition, gPublished[slot].definition, sizeof(gPublished[].definition));
		if (strlen(gPublished[slot].definition) >= sizeof(gPublished[].definition) - 2) return false;
	}
	return sSelectedHash[0] != '\0';
}

public void Site_Response(const char[] body, int status, any epoch)
{
	if (epoch != gSiteEpoch || !Site_Ready()) return;
	JSON_Object root = status == 200 ? json_decode(body) : null;
	bool valid = Site_Decode(root, sLocalHash);
	if (root != null) root.Cleanup();
	delete root;
	if (!valid)
	{
		Site_ResetRows();
		Site_Fallback();
		return;
	}
	gSiteWaiting = false;
	Site_Apply(epoch);
}

static void Site_Apply(int epoch)
{
	if (epoch != gSiteEpoch || !gMapStarted) return;
	// Never replace geometry halfway through a run if the HTTP response
	// arrived after the local fallback had already become available.
	for (int client = 1; client <= MaxClients; client++)
	{
		if (!gRun[client].active) continue;
		CreateTimer(1.0, Site_Deferred, epoch, TIMER_FLAG_NO_MAPCHANGE);
		return;
	}
	Layout_Clear();
	strcopy(gBspHash, sizeof(gBspHash), sSelectedHash);
	SplitDB_Map();
}

public Action Site_Deferred(Handle timer, int epoch)
{
	Site_Apply(epoch);
	return Plugin_Stop;
}
