// GlobalAPI's JSON encoder uses FloatToString (six decimals). Its records API
// truncates that serialized value to milliseconds. Formatting the float directly
// with %.3f can cross a millisecond boundary before it reaches the API.
void Capture_FormatGlobalTime(float time, char[] output, int capacity)
{
	GOKZTop_FormatRecordTime(time, output, capacity);
}

public void GOKZ_OnTimerStart_Post(int client, int course)
{
	if (!gRecordsEnabled.BoolValue || !IsClientInGame(client) || IsFakeClient(client)) return;
	if (Relay_IsRestoring(client))
	{
		// The producer will restore the archived UUID and cumulative evidence.
		// A real internal core start is not a fresh logical run.
		gRun[client] = false;
		return;
	}
	Relay_ResetClient(client);
	int mode = GOKZ_GetCoreOption(client, Option_Mode);
	gGUID[client][0] = gServer[client][0] = '\0';
	gRun[client] = mode >= 0 && mode <= 3 && GOKZ_GetCoreOption(client, Option_Style) == 0
		&& GOKZTop_GetServerSteamID(gServer[client], sizeof(gServer[]));
	if (!gRun[client]) return;
	// A client actually running mode 3 proves NKZ support; never query index 3 on stock GOKZ.
	gMode[client] = mode;
	gVersion[client] = GOKZ_GetModeVersion(mode);
	gValid[client] = gFreshMap && ServerSettingsValid() && ClientSettingsValid(client);
	char key[256];
	GOKZTop_GetHTTPConfig(gEnvironment[client], sizeof(gEnvironment[]), key, sizeof(key));
	UUID_GenerateV7(gGUID[client], sizeof(gGUID[]));
	if (GetFeatureStatus(FeatureType_Native, "GOKZ_DB_GetRunGUID") == FeatureStatus_Available)
	{
		char guid[37];
		if (GOKZ_DB_GetRunGUID(client, guid) == 36 && IsRecordUUID(guid) && guid[14] == '7') strcopy(gGUID[client], sizeof(gGUID[]), guid);
	}
}

JSON_Object Capture_Check(int client, int course, bool newRun = false)
{
	bool active = !newRun && gRun[client];
	char map[PLATFORM_MAX_PATH], bsp[PLATFORM_MAX_PATH], steam[32], server[37];
	GetCurrentMap(map, sizeof(map));
	Format(bsp, sizeof(bsp), "maps/%s.bsp", map);
	GetClientAuthId(client, AuthId_SteamID64, steam, sizeof(steam));
	// A temporary Steam outage must not erase a run that began authenticated.
	// Dispatch checks the live identity again against the persisted server.
	if (active ? !gServer[client][0] : !GOKZTop_GetServerSteamID(server, sizeof(server))) return null;
	int mode = GOKZ_GetCoreOption(client, Option_Mode);
	if (mode < 0 || mode > 3) return null;
	JSON_Object body = new JSON_Object();
	body.SetString("server_id", active ? gServer[client] : server);
	body.SetString("map_name", map);
	body.SetInt("bsp_size", FileSize(bsp, true));
	body.SetInt("stage", course);
	body.SetString("mode", gModeNames[mode]);
	body.SetInt("mode_version", GOKZ_GetModeVersion(mode));
	body.SetString("steamid64", steam);
	body.SetInt("style", GOKZ_GetCoreOption(client, Option_Style));
	body.SetInt("tickrate", RoundToNearest(1.0 / GetTickInterval()));
	JSON_Object integrity = new JSON_Object();
	integrity.SetBool("fresh_map", gFreshMap);
	integrity.SetBool("server_settings", ServerSettingsValid());
	integrity.SetBool("client_settings", ClientSettingsValid(client));
	integrity.SetBool("required_plugins", LibraryExists("gokz-anticheat") && LibraryExists("movementapi"));
	integrity.SetBool("timer_valid", !active || gValid[client]);
	integrity.SetBool("mode_stable", !active || (gMode[client] == mode && gVersion[client] == GOKZ_GetModeVersion(mode)));
	integrity.SetBool("anticheat_clear", !active || gValid[client]);
	body.SetObject("integrity", integrity);
	return body;
}

// Keep the v2 queue layout and the original record serialization. Only
// replace the closing brace once both it and the terminator will fit.
bool Capture_AppendSplits(char[] payload, int capacity, const char[] fields)
{
	int base = strlen(payload);
	int extra = strlen(fields);
	if (base < 3 || payload[0] != '{' || payload[base - 1] != '}' || base + extra >= capacity
		|| extra < 4 || fields[0] != ',' || fields[1] != '"' || fields[extra - 1] != '}') return false;
	strcopy(payload[base - 1], capacity - base + 1, fields);
	payload[base + extra - 1] = '}';
	payload[base + extra] = '\0';
	return true;
}

public void GOKZ_OnTimerEnd_Post(int client, int course, float time, int teleportsUsed)
{
	if (!gRun[client] || Relay_SuppressOrdinaryCapture(client)) return;
	JSON_Object body = Capture_Check(client, course);
	if (body == null) return;
	char timestamp[40], timeString[32], payload[sizeof(RecordJob::payload)], steam2[32];
	GetClientAuthId(client, AuthId_Steam2, steam2, sizeof(steam2));
	FormatTime(timestamp, sizeof(timestamp), "%Y-%m-%dT%H:%M:%S%z", GetTime());
	Capture_FormatGlobalTime(time, timeString, sizeof(timeString));
	body.SetString("time", timeString);
	body.SetString("finished_at", timestamp);
	body.SetInt("teleports", teleportsUsed);
	body.SetString("record_uuid", gGUID[client]);
	json_encode(body, payload, sizeof(payload));
	body.Cleanup();
	delete body;
	// Snapshot once while the finish is current. The worker must be able to
	// retry these same bytes after a restart or without the splits plugin.
	if (GetFeatureStatus(FeatureType_Native, "GOKZTop_GetRunSplits") == FeatureStatus_Available)
	{
		char fields[GOKZTOP_SPLIT_FIELDS_SIZE];
		if (GOKZTop_GetRunSplits(client, course, GOKZ_GetCoreOption(client, Option_Mode),
			GOKZ_GetCoreOption(client, Option_Style), time, fields, sizeof(fields))
			&& !Capture_AppendSplits(payload, sizeof(payload), fields))
			LogError("Invalid or oversized split fields for record %s, submitting without splits", gGUID[client]);
	}
	if (!Queue_Insert(gGUID[client], gEnvironment[client], gServer[client], payload, steam2))
	{
		LogError("CRITICAL: cannot persist completed run %s", gGUID[client]);
	}
	gRun[client] = false;
}
