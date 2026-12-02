// =====[ REQUESTS ]=====

int gI_CurrentMapTier;
int gI_TierMapSerial;
int gI_NextTierRequest;

void BuildTierPath(const char[] mapName, char[] path, int size)
{
	char encodedMapName[GOKZ_TOP_MAP_NAME_LENGTH * 3];
	URLEncode(mapName, encodedMapName, sizeof(encodedMapName));
	Format(path, size, "/v1/maps?name=%s&limit=1", encodedMapName);
}

public int Native_GetCurrentMapTier(Handle plugin, int numParams)
{
	RefreshCurrentMapTier();
	return gI_CurrentMapTier;
}

void RefreshCurrentMapTier()
{
	if (gI_CurrentMapTier || GetTime() < gI_NextTierRequest)
	{
		return;
	}
	// The retry interval exceeds the configured HTTP timeout.
	gI_NextTierRequest = GetTime() + 61;
	char map[GOKZ_TOP_MAP_NAME_LENGTH], path[GOKZ_TOP_MAX_PATH_LENGTH];
	GetCurrentDisplayMap(map, sizeof(map));
	BuildTierPath(map, path, sizeof(path));
	DataPack pack = new DataPack();
	pack.WriteCell(gI_TierMapSerial);
	pack.WriteString(map);
	SendRecordGETRequest(path, OnCurrentMapTier, pack);
}

public void OnCurrentMapTier(Handle request, bool failure, bool success, EHTTPStatusCode status, DataPack pack)
{
	pack.Reset();
	int serial = pack.ReadCell();
	char map[GOKZ_TOP_MAP_NAME_LENGTH];
	pack.ReadString(map, sizeof(map));
	delete pack;

	static char body[GOKZ_TOP_MAX_BODY_LENGTH];
	if (serial == gI_TierMapSerial && IsHTTPResponseOK(failure, success, status)
		&& ReadHTTPResponseBody(request, body, sizeof(body)))
	{
		JSON_Object rows = json_decode(body);
		if (rows != null && rows.IsArray && rows.Length == 1)
		{
			JSON_Object row = rows.GetObjectIndexed(0);
			char name[GOKZ_TOP_MAP_NAME_LENGTH];
			if (row != null && row.GetString("name", name, sizeof(name)) && StrEqual(name, map, false))
			{
				JSON_Object tiers = row.GetObject("tiers");
				int tier = tiers == null ? 0 : tiers.GetInt("OVR");
				if (1 <= tier && tier <= 7)
				{
					gI_CurrentMapTier = tier;
					LogMessage("GOKZ.TOP map tier: %s T%d", map, tier);
				}
			}
		}
		json_cleanup(rows);
	}
	delete request;
}

void RequestTier(int client)
{
	char mapName[GOKZ_TOP_MAP_NAME_LENGTH];
	GetCurrentDisplayMap(mapName, sizeof(mapName));

	char path[GOKZ_TOP_MAX_PATH_LENGTH];
	BuildTierPath(mapName, path, sizeof(path));

	DataPack pack = CreateRecordRequestPack(GOKZTopAPIRequest_Tier, GetClientUserId(client), 0, 0, 0, 0.0, 0.0, 0, false, mapName);
	if (!SendRecordGETRequest(path, OnRecordHTTPComplete, pack))
	{
		FallbackTierCommand(client);
	}
}

void RequestNubWR(int client, int mode)
{
	char mapName[GOKZ_TOP_MAP_NAME_LENGTH];
	GetCurrentDisplayMap(mapName, sizeof(mapName));

	char encodedMapName[GOKZ_TOP_MAP_NAME_LENGTH * 3];
	URLEncode(mapName, encodedMapName, sizeof(encodedMapName));

	char scope[8];
	GetRecordsScopeForMode(mode, scope, sizeof(scope));

	char path[GOKZ_TOP_MAX_PATH_LENGTH];
	Format(path, sizeof(path), "/v1/maps/wrs?map_name=%s&scope=%s&type=NUB", encodedMapName, scope);

	DataPack pack = CreateRecordRequestPack(GOKZTopAPIRequest_NubWR, GetClientUserId(client), 0, mode, GOKZ_TOP_RECORD_TYPE_NUB, 0.0, 0.0, 0, false, mapName);
	if (!SendRecordGETRequest(path, OnRecordHTTPComplete, pack))
	{
		RequestPB(client, mode, GOKZ_TOP_RECORD_TYPE_NUB, true, true);
	}
}

void RequestPB(int client, int mode, int recordType, bool printResult, bool joinSummary = false, const char[] wrLine = "")
{
	char steamID64[GOKZ_TOP_STEAMID64_LENGTH];
	if (!GetClientAuthId(client, AuthId_SteamID64, steamID64, sizeof(steamID64), true))
	{
		if (joinSummary) DeliverModeSummary(client, mode, wrLine, "");
		return;
	}

	char mapName[GOKZ_TOP_MAP_NAME_LENGTH];
	GetCurrentDisplayMap(mapName, sizeof(mapName));

	char encodedMapName[GOKZ_TOP_MAP_NAME_LENGTH * 3];
	URLEncode(mapName, encodedMapName, sizeof(encodedMapName));

	char scope[8];
	GetRecordsScopeForMode(mode, scope, sizeof(scope));

	char typeName[8];
	GetRecordTypeName(recordType, typeName, sizeof(typeName));

	char path[GOKZ_TOP_MAX_PATH_LENGTH];
	Format(path, sizeof(path),
		"/v1/records/pb?map_name=%s&stage=0&identifier=%s&scope=%s&type=%s&limit=1",
		encodedMapName,
		steamID64,
		scope,
		typeName);

	DataPack pack = CreateRecordRequestPack(joinSummary ? GOKZTopAPIRequest_JoinPB : GOKZTopAPIRequest_PB, GetClientUserId(client), GetClientUserId(client), mode, recordType, 0.0, 0.0, 0, printResult, mapName);
	if (joinSummary) pack.WriteString(wrLine);
	if (!SendRecordGETRequest(path, OnRecordHTTPComplete, pack) && joinSummary)
	{
		DeliverModeSummary(client, mode, wrLine, "");
	}
}

bool RequestPBDiff(int client, int mode, int recordType, float runTime, float oldTime, int oldPoints, bool hadBaseline, int serial)
{
	char steamID64[GOKZ_TOP_STEAMID64_LENGTH];
	if (!GetClientAuthId(client, AuthId_SteamID64, steamID64, sizeof(steamID64), true))
	{
		return false;
	}

	char mapName[GOKZ_TOP_MAP_NAME_LENGTH];
	GetCurrentDisplayMap(mapName, sizeof(mapName));

	char encodedMapName[GOKZ_TOP_MAP_NAME_LENGTH * 3];
	URLEncode(mapName, encodedMapName, sizeof(encodedMapName));

	char scope[8];
	GetRecordsScopeForMode(mode, scope, sizeof(scope));

	char typeName[8];
	GetRecordTypeName(recordType, typeName, sizeof(typeName));

	char path[GOKZ_TOP_MAX_PATH_LENGTH];
	Format(path, sizeof(path),
		"/v1/records/pb?map_name=%s&stage=0&identifier=%s&scope=%s&type=%s&limit=1",
		encodedMapName,
		steamID64,
		scope,
		typeName);

	DataPack pack = CreateRecordRequestPack(GOKZTopAPIRequest_PBDiff, GetClientUserId(client), GetClientUserId(client), mode, recordType, runTime, oldTime, oldPoints, hadBaseline, mapName, serial);
	return SendRecordGETRequest(path, OnRecordHTTPComplete, pack);
}



// =====[ HTTP FLOW ]=====

DataPack CreateRecordRequestPack(GOKZTopAPIRequestType requestType, int userID, int targetUserID, int mode, int recordType,
	float runTime, float oldTime, int oldPoints, bool flag, const char[] mapName, int serial = 0)
{
	CheckRecordsEnvironment();
	DataPack pack = new DataPack();
	pack.WriteCell(view_as<int>(requestType));
	pack.WriteCell(userID);
	pack.WriteCell(targetUserID);
	pack.WriteCell(mode);
	pack.WriteCell(recordType);
	pack.WriteFloat(runTime);
	pack.WriteFloat(oldTime);
	pack.WriteCell(oldPoints);
	pack.WriteCell(flag ? 1 : 0);
	pack.WriteString(mapName);
	pack.WriteCell(serial);
	pack.WriteString(gC_RecordsEnvironment);
	int target = GetClientOfUserId(targetUserID);
	pack.WriteCell(target != 0 ? GetPBRevision(target, mode, recordType, mapName) : 0);
	return pack;
}

void ReadRecordRequestPack(DataPack pack, GOKZTopAPIRequestType &requestType, int &userID, int &targetUserID, int &mode,
	int &recordType, float &runTime, float &oldTime, int &oldPoints, bool &flag, char[] mapName, int mapNameLength)
{
	pack.Reset();
	requestType = view_as<GOKZTopAPIRequestType>(pack.ReadCell());
	userID = pack.ReadCell();
	targetUserID = pack.ReadCell();
	mode = pack.ReadCell();
	recordType = pack.ReadCell();
	runTime = pack.ReadFloat();
	oldTime = pack.ReadFloat();
	oldPoints = pack.ReadCell();
	flag = pack.ReadCell() != 0;
	pack.ReadString(mapName, mapNameLength);
}

bool SendRecordGETRequest(const char[] path, SteamWorksHTTPRequestCompleted callback, DataPack pack)
{
	if (!BuildAPIURL(path, gC_RequestURLBuffer, sizeof(gC_RequestURLBuffer)))
	{
		delete pack;
		return false;
	}

	Handle request = SteamWorks_CreateHTTPRequest(k_EHTTPMethodGET, gC_RequestURLBuffer);
	if (request == null)
	{
		LogError("[gokz-top-core] Failed to create GET request for %s", path);
		delete pack;
		return false;
	}

	SteamWorks_SetHTTPRequestContextValue(request, pack);
	SteamWorks_SetHTTPCallbacks(request, callback);
	SteamWorks_SetHTTPRequestHeaderValue(request, "Accept", "application/json");
	SteamWorks_SetHTTPRequestHeaderValue(request, "X-Request-Origin", "gokz-top-core/" ... GOKZ_TOP_VERSION);
	SteamWorks_SetHTTPRequestHeaderValue(request, "User-Agent", GOKZ_TOP_USER_AGENT);
	SteamWorks_SetHTTPRequestUserAgentInfo(request, GOKZ_TOP_USER_AGENT);
	SteamWorks_SetHTTPRequestAbsoluteTimeoutMS(request, gCV_RequestTimeout.IntValue * 1000);
	ApplyAuthHeaders(request);

	if (gCV_Debug.BoolValue)
	{
		LogMessage("[gokz-top-core] GET %s", path);
	}

	if (!SteamWorks_SendHTTPRequest(request))
	{
		LogError("[gokz-top-core] Failed to send GET request for %s", path);
		delete pack;
		delete request;
		return false;
	}

	return true;
}

public void OnRecordHTTPComplete(Handle request, bool failure, bool requestSuccessful, EHTTPStatusCode statusCode, DataPack pack)
{
	GOKZTopAPIRequestType requestType;
	int userID;
	int targetUserID;
	int mode;
	int recordType;
	float runTime;
	float oldTime;
	int oldPoints;
	bool flag;
	char mapName[GOKZ_TOP_MAP_NAME_LENGTH];
	ReadRecordRequestPack(pack, requestType, userID, targetUserID, mode, recordType, runTime, oldTime, oldPoints, flag, mapName, sizeof(mapName));

	int serial = pack.ReadCell();
	char environment[512];
	pack.ReadString(environment, sizeof(environment));
	int revision = pack.ReadCell();
	char wrLine[512], pbLine[512];
	if (requestType == GOKZTopAPIRequest_JoinPB) pack.ReadString(wrLine, sizeof(wrLine));
	CheckRecordsEnvironment();
	int client = GetClientOfUserId(userID);
	char currentMap[GOKZ_TOP_MAP_NAME_LENGTH];
	GetCurrentDisplayMap(currentMap, sizeof(currentMap));
	bool diffRequest = requestType == GOKZTopAPIRequest_PBDiff;
	if (client == 0 || !IsClientInGame(client) || !StrEqual(mapName, currentMap) || !StrEqual(environment, gC_RecordsEnvironment)
		|| ((requestType == GOKZTopAPIRequest_NubWR || requestType == GOKZTopAPIRequest_JoinPB) && GetClientMode(client) != mode)
		|| (diffRequest && !IsCurrentPBFinish(client, mode, recordType, serial)))
	{
		delete pack;
		delete request;
		return;
	}

	if (diffRequest) gPBFinish[client][mode * 2 + recordType].busy = false;

	char body[GOKZ_TOP_MAX_BODY_LENGTH];
	if (!IsHTTPResponseOK(failure, requestSuccessful, statusCode) || !ReadHTTPResponseBody(request, body, sizeof(body)))
	{
		if (requestType == GOKZTopAPIRequest_NubWR)
		{
			RequestPB(client, mode, GOKZ_TOP_RECORD_TYPE_NUB, true, true);
		}
		else if (requestType == GOKZTopAPIRequest_JoinPB)
		{
			DeliverModeSummary(client, mode, wrLine, "");
		}
		if (requestType == GOKZTopAPIRequest_Tier)
		{
			FallbackTierCommand(client);
		}
		else if (gCV_Debug.BoolValue)
		{
			LogMessage("[gokz-top-core] Record request failed type=%d status=%d", requestType, statusCode);
		}

		delete pack;
		delete request;
		return;
	}

	switch (requestType)
	{
		case GOKZTopAPIRequest_Tier:
		{
			HandleTierResponse(client, mapName, body);
		}
		case GOKZTopAPIRequest_NubWR:
		{
			bool ownWR = FormatNubWRLine(client, mode, mapName, body, wrLine, sizeof(wrLine));
			RequestPB(client, mode, GOKZ_TOP_RECORD_TYPE_NUB, !ownWR, true, wrLine);
		}
		case GOKZTopAPIRequest_PB, GOKZTopAPIRequest_JoinPB:
		{
			HandlePBResponse(client, targetUserID, mode, recordType, mapName, flag, body, revision, requestType == GOKZTopAPIRequest_JoinPB, pbLine, sizeof(pbLine));
			if (requestType == GOKZTopAPIRequest_JoinPB) DeliverModeSummary(client, mode, wrLine, pbLine);
			else if (pbLine[0]) GOKZ_PrintToChat(client, false, "%s", pbLine);
		}
		case GOKZTopAPIRequest_PBDiff:
		{
			HandlePBDiffResponse(client, mode, recordType, mapName, runTime, oldTime, oldPoints, flag, body, revision);
		}
	}

	delete pack;
	delete request;
}



// =====[ RESPONSE HANDLERS ]=====

void HandleTierResponse(int client, const char[] mapName, const char[] body)
{
	int kztTier;
	int skzTier;
	int vnlTier;
	if (!ParseMapTiersResponse(body, kztTier, skzTier, vnlTier))
	{
		FallbackTierCommand(client);
		return;
	}

	char kztTierDisplay[32];
	char skzTierDisplay[32];
	char vnlTierDisplay[32];
	FormatTierDisplay(kztTier, kztTierDisplay, sizeof(kztTierDisplay));
	FormatTierDisplay(skzTier, skzTierDisplay, sizeof(skzTierDisplay));
	FormatTierDisplay(vnlTier, vnlTierDisplay, sizeof(vnlTierDisplay));

	GOKZ_PrintToChat(client, false, "%s{purple}%s{default} - {bluegrey}KZT{default} %s - {bluegrey}SKZ{default} %s - {bluegrey}VNL{default} %s",
		GOKZ_TOP_CHAT_PREFIX,
		mapName,
		kztTierDisplay,
		skzTierDisplay,
		vnlTierDisplay);
}

bool FormatNubWRLine(int client, int mode, const char[] mapName, const char[] body, char[] line, int size)
{
	float wrTime;
	if (!ParseWRResponse(body, wrTime) || wrTime <= 0.0)
	{
		if (IsEmptyRecordList(body))
		{
			FormatEx(line, size, "%s%T", GOKZ_TOP_CHAT_PREFIX, "No NUB Record", client, mapName, gC_RecordModeNames[mode]);
		}
		return false;
	}

	char holder[32], player[32];
	bool ownWR = ExtractJSONString(body, "steamid64", holder, sizeof(holder))
		&& GetClientAuthId(client, AuthId_SteamID64, player, sizeof(player)) && StrEqual(holder, player);
	char time[32];
	FormatDuration(time, sizeof(time), wrTime);
	FormatEx(line, size, "%s{purple}%s{default} - {bluegrey}%s{default} - {gold}NUB{default} %s [ {lightgreen}%s{default} ]",
		GOKZ_TOP_CHAT_PREFIX,
		mapName,
		gC_RecordModeNames[mode],
		ownWR ? "WR / PB" : "WR", time);
	return ownWR;
}

void HandlePBResponse(int client, int targetUserID, int mode, int recordType, const char[] mapName, bool printResult, const char[] body, int revision, bool joinSummary, char[] line, int size)
{
	float pbTime;
	int pbPoints;
	char createdOn[64];
	if (!ParsePBResponse(body, pbTime, pbPoints, createdOn, sizeof(createdOn)) || pbTime <= 0.0)
	{
		if (joinSummary && printResult && IsEmptyRecordList(body) && GetPBRevision(client, mode, recordType, mapName) == revision)
		{
			FormatEx(line, size, "%s%T", GOKZ_TOP_CHAT_PREFIX, "NUB PB Unfinished", client);
		}
		return;
	}

	char dateOnly[GOKZ_TOP_DATE_LENGTH];
	ISODateOnly(createdOn, dateOnly, sizeof(dateOnly));

	int target = GetClientOfUserId(targetUserID);
	if (target != 0)
	{
		if (!StorePB(target, mode, recordType, mapName, pbTime, pbPoints, dateOnly, revision)) return;
	}

	if (printResult)
	{
		FormatPBLine(line, size, client, mode, recordType, mapName, pbTime, pbPoints, dateOnly, joinSummary);
	}
}

void HandlePBDiffResponse(int client, int mode, int recordType, const char[] mapName, float runTime, float oldTime, int oldPoints, bool hadBaseline, const char[] body, int revision = -1)
{
	float fetchedTime;
	int fetchedPoints;
	char createdOn[64];
	if (!ParsePBResponse(body, fetchedTime, fetchedPoints, createdOn, sizeof(createdOn)) || fetchedTime <= 0.0)
	{
		return;
	}

	// Ingestion may still be queued or in flight. Never label old metadata as a new PB.
	if (fetchedTime > runTime)
	{
		int bucket = mode * 2 + recordType;
		if (!hadBaseline && !gPBFinish[client][bucket].hasBaseline)
		{
			gPBFinish[client][bucket].hasBaseline = true;
			gPBFinish[client][bucket].oldTime = fetchedTime;
			gPBFinish[client][bucket].oldPoints = fetchedPoints;
		}
		return;
	}

	char dateOnly[GOKZ_TOP_DATE_LENGTH];
	ISODateOnly(createdOn, dateOnly, sizeof(dateOnly));
	if (!StorePB(client, mode, recordType, mapName, fetchedTime, fetchedPoints, dateOnly, revision)) return;
	bool improved = hadBaseline && runTime < oldTime && fetchedTime == runTime;
	PrintPBLineWithDiff(client, mode, recordType, mapName, fetchedTime, runTime, fetchedPoints, dateOnly,
		improved || fetchedTime < runTime || hadBaseline, improved ? oldTime : fetchedTime, improved ? oldPoints : fetchedPoints);
	gPBFinish[client][mode * 2 + recordType].active = false;
}
