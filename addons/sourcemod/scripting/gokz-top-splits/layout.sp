// Slot zero is the shared route. An explicit disabled override masks it.
static bool sDefined[MODE_COUNT + 1];
bool gEnabled[MODE_COUNT + 1];
int gCount[MODE_COUNT + 1], gTiming[MODE_COUNT + 1];
char gLayoutId[MODE_COUNT + 1][37];
SplitMarker gMarks[MODE_COUNT + 1][MAX_SPLITS];

void Layout_Clear()
{
	++gMapEpoch;
	gCourseID = 0;
	for (int slot = 0; slot <= MODE_COUNT; slot++)
	{
		sDefined[slot] = false;
		gEnabled[slot] = false;
		gCount[slot] = 0;
	}
	for (int client = 1; client <= MaxClients; client++)
	{
		Review_Reset(client);
		Split_Cancel(client);
		PB_Clear(client);
	}
}

int Layout_For(int mode)
{
	if (mode < 0 || mode >= MODE_COUNT || !gCourseID) return -1;
	int slot = sDefined[mode + 1] ? mode + 1 : 0;
	return gEnabled[slot] ? slot : -1;
}

bool Split_UUID(const char[] id)
{
	if (strlen(id) != 36) return false;
	for (int i = 0; i < 36; i++)
	{
		if (i == 8 || i == 13 || i == 18 || i == 23)
		{
			if (id[i] != '-') return false;
		}
		else if (!IsCharNumeric(id[i]) && !(id[i] >= 'a' && id[i] <= 'f') && !(id[i] >= 'A' && id[i] <= 'F')) return false;
	}
	return true;
}

void Layout_Seed()
{
	gSeedJson[0] = '\0';
	gBspHash[0] = '\0';
	gSeedMode = -1;
	char map[PLATFORM_MAX_PATH], display[PLATFORM_MAX_PATH], path[PLATFORM_MAX_PATH];
	GetCurrentMap(map, sizeof(map));
	GetMapDisplayName(map, display, sizeof(display));
	FormatEx(path, sizeof(path), "maps/%s.bsp", map);
	gSiteBytes = FileSize(path, true);
	if (gSiteBytes <= 0) return;

	// A hash-only manifest lets servers consume and cache API layouts
	// without distributing a matching local course definition.
	BuildPath(Path_SM, path, sizeof(path), "configs/gokz-top-splits/%s.sha256", display);
	File manifest = OpenFile(path, "r");
	if (manifest != null)
	{
		char line[96], parts[2][65];
		if (manifest.ReadLine(line, sizeof(line)) && ExplodeString(line, " ", parts, 2, 65) == 2
			&& SplitDB_Hex(parts[0], 64) && StringToInt(parts[1]) == gSiteBytes)
			strcopy(gBspHash, sizeof(gBspHash), parts[0]);
		delete manifest;
	}
	BuildPath(Path_SM, path, sizeof(path), "configs/gokz-top-splits/%s.json", display);
	File file = OpenFile(path, "r");
	if (file == null) return;

	char header[256], fields[7][65];
	bool valid = file.ReadLine(header, sizeof(header));
	TrimString(header);
	valid = valid && ExplodeString(header, " ", fields, sizeof(fields), sizeof(fields[])) == 7;
	valid = valid && Split_UUID(fields[0]) && SplitDB_Hex(fields[1], 64);
	valid = valid && gSiteBytes == StringToInt(fields[2]) && (!gBspHash[0] || StrEqual(gBspHash, fields[1]));
	gSeedMode = StringToInt(fields[3]);
	gSeedRevision = StringToInt(fields[4]);
	gSeedTiming = StringToInt(fields[5]);
	gSeedEnabled = StringToInt(fields[6]) == 1;
	valid = valid && gSeedMode >= -1 && gSeedMode < MODE_COUNT && gSeedRevision > 0 && gSeedTiming > 0;
	valid = valid && file.ReadLine(gSeedJson, sizeof(gSeedJson)) && strlen(gSeedJson) < sizeof(gSeedJson) - 1;
	delete file;
	if (!valid)
	{
		LogError("Invalid split seed or BSP size mismatch on %s", display);
		gSeedJson[0] = '\0';
		return;
	}
	TrimString(gSeedJson);
	strcopy(gSeedId, sizeof(gSeedId), fields[0]);
	strcopy(gBspHash, sizeof(gBspHash), fields[1]);
}

static bool Layout_Marker(JSON_Object obj, SplitMarker marker)
{
	if (obj == null || obj.IsArray || obj.GetKeyType("key") != Type_String || obj.GetKeyLength("key") >= sizeof(marker.key)
		|| obj.GetKeyType("version") != Type_Int || obj.GetKeyType("poly") != Type_Object) return false;
	obj.GetString("key", marker.key, sizeof(marker.key));
	if (!marker.key[0]) return false;
	for (int j = 0; marker.key[j]; j++)
		if (!IsCharAlpha(marker.key[j]) && !IsCharNumeric(marker.key[j]) && marker.key[j] != '_') return false;
	marker.version = obj.GetInt("version");
	if (marker.version <= 0) return false;
	char kind[24];
	obj.GetString("kind", kind, sizeof(kind));
	if (StrEqual(kind, "gate"))
	{
		if (obj.GetKeyType("axis") != Type_Int || obj.GetKeyType("sign") != Type_Int) return false;
		marker.kind = Split_Gate;
		marker.axis = obj.GetInt("axis");
		marker.sign = obj.GetInt("sign");
		if ((marker.axis != 0 && marker.axis != 1) || (marker.sign != 1 && marker.sign != -1)) return false;
	}
	else if (StrEqual(kind, "landing")) marker.kind = Split_Landing;
	else if (StrEqual(kind, "teleport"))
	{
		if (obj.GetKeyType("hammer") != Type_Int || obj.GetKeyType("destination") != Type_String
			|| obj.GetKeyLength("destination") >= sizeof(marker.destination)) return false;
		marker.kind = Split_Teleport;
		marker.hammer = obj.GetInt("hammer");
		obj.GetString("destination", marker.destination, sizeof(marker.destination));
		if (marker.hammer < 1 || !marker.destination[0]) return false;
	}
	else return false;

	JSON_Object points = obj.GetObject("poly");
	if (points == null || !points.IsArray) return false;
	marker.count = points.Length;
	if (marker.count < 3 || marker.count > MAX_POINTS) return false;
	for (int i = 0; i < marker.count; i++)
	{
		if (points.GetKeyTypeIndexed(i) != Type_Object) return false;
		JSON_Object point = points.GetObjectIndexed(i);
		if (point == null || !point.IsArray || point.Length != 3) return false;
		for (int j = 0; j < 3; j++)
		{
			if (point.GetKeyTypeIndexed(j) == Type_Int) marker.xyz[3*i+j] = float(point.GetIntIndexed(j));
			else if (point.GetKeyTypeIndexed(j) == Type_Float) marker.xyz[3*i+j] = point.GetFloatIndexed(j);
			else return false;
			if (!(FloatAbs(marker.xyz[3*i+j]) <= 65536.0)) return false;
		}
		if (marker.kind == Split_Landing && marker.xyz[3*i+2] != marker.xyz[2]) return false;
		if (marker.kind == Split_Gate && marker.xyz[3*i+marker.axis] != marker.xyz[marker.axis]) return false;
	}
	return true;
}

// Slot -1 validates a candidate without editing the live layout.
bool Layout_Parse(int slot, JSON_Object obj)
{
	if (obj == null || obj.IsArray || obj.GetKeyType("schema_version") != Type_Int || obj.GetInt("schema_version") != 1
		|| obj.GetKeyType("is_unordered") != Type_Bool || obj.GetKeyType("markers") != Type_Object) return false;
	JSON_Object marks = obj.GetObject("markers");
	if (marks == null || !marks.IsArray || marks.Length > MAX_SPLITS) return false;
	int count = marks.Length;
	if (count && obj.GetBool("is_unordered")) return false;
	char keys[MAX_SPLITS][32];
	for (int i = 0; i < count; i++)
	{
		SplitMarker mark;
		if (marks.GetKeyTypeIndexed(i) != Type_Object || !Layout_Marker(marks.GetObjectIndexed(i), mark)) return false;
		for (int j = 0; j < i; j++)
			if (StrEqual(keys[j], mark.key)) return false;
		strcopy(keys[i], sizeof(keys[]), mark.key);
		if (slot >= 0)
		{
			Review_Geometry(mark);
			gMarks[slot][i] = mark;
		}
	}
	if (slot >= 0) gCount[slot] = count;
	return true;
}

void Split_LayoutReady(int mode, const char[] id, int timing, bool enabled, const char[] definition)
{
	if (mode < -1 || mode >= MODE_COUNT) return;
	int slot = mode + 1;
	sDefined[slot] = true;
	gEnabled[slot] = false;
	if (!enabled || timing < 1 || !Split_UUID(id)) return;
	JSON_Object obj = json_decode(definition);
	bool valid = Layout_Parse(slot, obj);
	if (obj != null) obj.Cleanup();
	delete obj;
	if (!valid)
	{
		LogError("Could not parse split layout %s", id);
		return;
	}
	gTiming[slot] = timing;
	strcopy(gLayoutId[slot], sizeof(gLayoutId[]), id);
	gEnabled[slot] = true;
}
