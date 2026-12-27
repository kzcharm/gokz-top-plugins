// Availability belongs to the configured gokz.top environment, not GlobalAPI.
enum RecordFilterDecision
{
	RecordFilters_Unknown,
	RecordFilters_Supported,
	RecordFilters_Unsupported
};

static StringMap sFilterFlags, sFilterNext, sFilterFreshUntil;
static bool sFilterBusy;

void Eligibility_Init()
{
	delete sFilterFlags;
	delete sFilterNext;
	delete sFilterFreshUntil;
	sFilterFlags = new StringMap();
	sFilterNext = new StringMap();
	sFilterFreshUntil = new StringMap();
}

void Eligibility_Key(const char[] environment, const char[] map, char[] key, int capacity)
{
	Format(key, capacity, "%s|%s", environment, map);
}

// Six bits per course: VNL/SKZ/KZT NUB and PRO. NKZ uses KZT's bits.
int Eligibility_Mask(int mode, int teleports)
{
	if (mode == 3) mode = 2;
	if (mode < 0 || mode > 2) return 0;
	return (teleports > 0 ? 1 : 3) << (mode * 2);
}

void FilterPath(const char[] key, char[] path, int size)
{
	int hash = 5381;
	for (int i; key[i]; i++) hash = hash * 33 + key[i];
	FormatEx(path, size, "%s/filters/%08x.bin", gSpool, hash);
}

bool Eligibility_Load(const char[] environment, const char[] map, int flags[256])
{
	char key[1024];
	Eligibility_Key(environment, map, key, sizeof(key));
	if (sFilterFlags.GetArray(key, flags, sizeof(flags))) return true;
	char path[PLATFORM_MAX_PATH], stored[1024];
	FilterPath(key, path, sizeof(path));
	File input = OpenFile(path, "rb");
	if (input == null) return false;
	bool valid = input.ReadString(stored, sizeof(stored)) > 0 && StrEqual(key, stored)
		&& input.Read(flags, sizeof(flags), 4) == sizeof(flags);
	delete input;
	if (valid) sFilterFlags.SetArray(key, flags, sizeof(flags));
	return valid;
}

void Eligibility_Store(const char[] environment, const char[] map, const int flags[256], bool refreshed = true)
{
	char key[1024];
	Eligibility_Key(environment, map, key, sizeof(key));
	// A single record rejection only revokes its own bits. It does not refresh
	// unrelated eligibility decisions or extend the lifetime of an old denial.
	if (refreshed)
	{
		int expires = GetTime() + 60;
		sFilterNext.SetValue(key, expires);
		sFilterFreshUntil.SetValue(key, expires);
	}
	int previous[256];
	bool changed = !sFilterFlags.GetArray(key, previous, sizeof(previous));
	for (int i; i < sizeof(previous) && !changed; i++) changed = previous[i] != flags[i];
	if (!changed) return;
	sFilterFlags.SetArray(key, flags, sizeof(flags));
	char path[PLATFORM_MAX_PATH], temp[PLATFORM_MAX_PATH];
	FormatEx(path, sizeof(path), "%s/filters", gSpool);
	if (!DirExists(path) && !CreateDirectory(path, 448)) return;
	FilterPath(key, path, sizeof(path));
	FormatEx(temp, sizeof(temp), "%s.tmp", path);
	File output = OpenFile(temp, "wb");
	if (output == null) return;
	bool ok = output.WriteString(key, true) && output.Write(flags, sizeof(flags), 4) && output.Flush();
	delete output;
	if (!ok) { DeleteFile(temp); return; }
	if (FileExists(path)) DeleteFile(path);
	RenameFile(path, temp);
}

RecordFilterDecision Eligibility_Check(const char[] environment, const char[] map, int stage, int mode, int teleports)
{
	if (stage < 0 || stage > 255 || mode < 0 || mode > 3 || teleports < 0) return RecordFilters_Unknown;
	int flags[256];
	bool known = Eligibility_Load(environment, map, flags);
	Eligibility_Ensure(environment, map);
	if (!known) return RecordFilters_Unknown;
	if (flags[stage] & Eligibility_Mask(mode, teleports)) return RecordFilters_Supported;
	// Disk snapshots and failed refreshes can never authorize dropping a finish.
	char key[1024];
	int expires;
	Eligibility_Key(environment, map, key, sizeof(key));
	return sFilterFreshUntil.GetValue(key, expires) && expires > GetTime() ? RecordFilters_Unsupported : RecordFilters_Unknown;
}

RecordFilterDecision Eligibility_Payload(const char[] environment, const char[] payload)
{
	JSON_Object body = json_decode(payload);
	if (body == null) return RecordFilters_Unknown;
	char map[PLATFORM_MAX_PATH], modeName[8];
	body.GetString("map_name", map, sizeof(map));
	body.GetString("mode", modeName, sizeof(modeName));
	int mode = -1;
	for (int index = 0; index < 4; index++) if (StrEqual(modeName, gModeNames[index])) mode = index;
	RecordFilterDecision result = RecordFilters_Unknown;
	if (map[0] && body.HasKey("stage") && body.HasKey("teleports"))
	{
		result = Eligibility_Check(environment, map, body.GetInt("stage"), mode, body.GetInt("teleports"));
	}
	body.Cleanup(); delete body;
	return result;
}

void Eligibility_PrefetchCurrent()
{
	char environment[512], key[256], map[PLATFORM_MAX_PATH];
	GOKZTop_GetHTTPConfig(environment, sizeof(environment), key, sizeof(key));
	GetCurrentMap(map, sizeof(map));
	Eligibility_Ensure(environment, map);
}

void Eligibility_Ensure(const char[] environment, const char[] map)
{
	char key[1024];
	Eligibility_Key(environment, map, key, sizeof(key));
	int next;
	if (sFilterBusy || (sFilterNext.GetValue(key, next) && next > GetTime())) return;
	sFilterNext.SetValue(key, GetTime() + 15);
	Eligibility_Request(environment, map, 0);
}

void Eligibility_Request(const char[] environment, const char[] map, int mapID)
{
	char path[1024], url[1600];
	if (mapID > 0) Format(path, sizeof(path), "/v0/record_filters?map_ids=%d&tickrates=128&limit=10000", mapID);
	else
	{
		char encoded[PLATFORM_MAX_PATH * 3];
		int written;
		for (int index = 0; map[index] && written + 3 < sizeof(encoded); index++)
		{
			int value = map[index] & 255;
			if ((value >= 'a' && value <= 'z') || (value >= 'A' && value <= 'Z') || (value >= '0' && value <= '9') || value == '_' || value == '-' || value == '.') encoded[written++] = value;
			else written += Format(encoded[written], sizeof(encoded) - written, "%%%02X", value);
		}
		encoded[written] = '\0';
		Format(path, sizeof(path), "/v0/maps/name/%s", encoded);
	}
	if (!GOKZTop_BuildAPIURL(environment, path, url, sizeof(url))) return;
	Handle request = SteamWorks_CreateHTTPRequest(k_EHTTPMethodGET, url);
	if (request == null) return;
	DataPack context = new DataPack();
	context.WriteString(environment); context.WriteString(map); context.WriteCell(mapID);
	SteamWorks_SetHTTPRequestContextValue(request, context);
	SteamWorks_SetHTTPCallbacks(request, OnRecordFiltersComplete);
	SteamWorks_SetHTTPRequestAbsoluteTimeoutMS(request, 10000);
	sFilterBusy = true;
	if (!SteamWorks_SendHTTPRequest(request))
	{
		sFilterBusy = false;
		delete context; delete request;
	}
}

bool Eligibility_ParseFilters(const char[] response, int mapID, int flags[256])
{
	JSON_Object rows = json_decode(response);
	if (rows == null) return false;
	for (int stage = 0; stage < 256; stage++) flags[stage] = 0;
	int length = rows.IsArray ? rows.Length : -1;
	bool valid = length >= 0 && length < 10000;
	for (int index = 0; valid && index < length; index++)
	{
		JSON_Object row = rows.GetObjectIndexed(index);
		if (row == null || !row.HasKey("map_id") || !row.HasKey("stage") || !row.HasKey("mode_id") || !row.HasKey("tickrate") || !row.HasKey("has_teleports")) { valid = false; break; }
		int stage = row.GetInt("stage"), modeID = row.GetInt("mode_id");
		int mode = modeID == 202 ? 0 : (modeID == 201 ? 1 : (modeID == 200 ? 2 : -1));
		if (row.GetInt("map_id") != mapID || row.GetInt("tickrate") != 128 || stage < 0 || stage > 255 || mode < 0) continue;
		flags[stage] |= 1 << (mode * 2 + (row.GetBool("has_teleports") ? 0 : 1));
	}
	rows.Cleanup(); delete rows;
	return valid;
}

public void OnRecordFiltersComplete(Handle request, bool failure, bool successful, EHTTPStatusCode statusCode, DataPack context)
{
	context.Reset();
	char environment[512], map[PLATFORM_MAX_PATH];
	context.ReadString(environment, sizeof(environment)); context.ReadString(map, sizeof(map));
	int mapID = context.ReadCell();
	delete context;
	sFilterBusy = false;
	int flags[256];
	if (!failure && successful && statusCode == k_EHTTPStatusCode404NotFound && mapID == 0) Eligibility_Store(environment, map, flags);
	else if (!failure && successful && statusCode == k_EHTTPStatusCode200OK)
	{
		int length;
		if (SteamWorks_GetHTTPResponseBodySize(request, length) && length > 0 && length < 1048576)
		{
			char[] response = new char[length + 1];
			if (HTTP_ReadBody(request, response, length + 1))
			{
				if (mapID > 0)
				{
					if (Eligibility_ParseFilters(response, mapID, flags)) Eligibility_Store(environment, map, flags);
				}
				else
				{
					JSON_Object body = json_decode(response);
					if (body != null)
					{
						char returned[PLATFORM_MAX_PATH]; body.GetString("name", returned, sizeof(returned));
						if (StrEqual(returned, map) && body.HasKey("validated") && body.GetInt("id") > 0)
						{
							if (body.GetBool("validated")) Eligibility_Request(environment, map, body.GetInt("id"));
							else Eligibility_Store(environment, map, flags);
						}
						body.Cleanup(); delete body;
					}
				}
			}
		}
	}
	delete request;
}

bool Eligibility_IsFilterRejection(const char[] response)
{
	JSON_Object body = json_decode(response);
	if (body == null) return false;
	JSON_Object detail = body.GetObject("detail");
	JSON_Object checks = detail != null ? detail.GetObject("checks") : null;
	bool unsupported = checks != null && checks.HasKey("filter") && !checks.GetBool("filter");
	body.Cleanup(); delete body;
	return unsupported;
}

void Eligibility_RejectQueued(const char[] id)
{
	RecordJob job;
	if (!JobRead(id, job) || job.canonical[0]) return;
	char payload[4096], environment[512];
	strcopy(payload, sizeof(payload), job.payload);
	strcopy(environment, sizeof(environment), job.environment);
	JSON_Object body = json_decode(payload);
	if (body != null)
	{
		char map[PLATFORM_MAX_PATH], modeName[8], key[1024];
		body.GetString("map_name", map, sizeof(map)); body.GetString("mode", modeName, sizeof(modeName));
		int mode = -1, stage = body.GetInt("stage"), flags[256];
		for (int index = 0; index < 4; index++) if (StrEqual(modeName, gModeNames[index])) mode = index;
		if (stage >= 0 && stage < 256 && mode >= 0 && Eligibility_Load(environment, map, flags))
		{
			flags[stage] &= ~Eligibility_Mask(mode, body.GetInt("teleports"));
			Eligibility_Store(environment, map, flags, false);
		}
		Eligibility_Key(environment, map, key, sizeof(key));
		sFilterNext.SetValue(key, 0);
		body.Cleanup(); delete body;
	}
	Eligibility_Discard(id);
}

void Eligibility_Discard(const char[] id)
{
	if (!IsRecordUUID(id)) return;
	RecordJob job;
	if (JobRead(id, job) && !job.canonical[0]) DropJob(id);
}
