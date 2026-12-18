#define CheckMark(%1) ((%1) ? "{green}✓" : "{darkred}X")

public Action Command_Queue(int client, int args)
{
	if (args > 0)
	{
		char id[37], query[256];
		GetCmdArg(1, id, sizeof(id));
		if (!IsRecordUUID(id)) { ReplyToCommand(client, "[gokz.top] Supply a record UUID."); return Plugin_Handled; }
		Format(query, sizeof(query), "SELECT environment,server,state,attempts,next,error,payload FROM jobs WHERE id='%s'", id);
		DBResultSet row = SQL_Query(gDB, query);
		if (row != null && row.FetchRow())
		{
			char value[4096];
			for (int column = 0; column < 7; column++)
			{
				row.FetchString(column, value, sizeof(value));
				ReplyToCommand(client, "[gokz.top] %d: %s", column, value);
			}
		}
		delete row;
		return Plugin_Handled;
	}
	char environment[512], key[256], server[37];
	GOKZTop_GetHTTPConfig(environment, sizeof(environment), key, sizeof(key));
	GOKZTop_GetServerSteamID(server, sizeof(server));
	ReplyToCommand(client, "[gokz.top] API=%s server=%s credentials=%s busy=%d last=%s", environment, server, key[0] ? "configured" : "missing", gBusy, gLastStatus);
	ReplyToCommand(client, "[gokz.top] Queue summary (use sm_toprecords_queue UUID for details):");
	DBResultSet rows = SQL_Query(gDB, "SELECT state,count(*) FROM jobs GROUP BY state");
	while (rows != null && rows.FetchRow())
	{
		char state[32]; rows.FetchString(0, state, sizeof(state));
		ReplyToCommand(client, "[gokz.top] %s: %d", state, rows.FetchInt(1));
	}
	delete rows;
	return Plugin_Handled;
}

public Action Command_Retry(int client, int args)
{
	char id[37], query[512];
	if (args > 0)
	{
		GetCmdArg(1, id, sizeof(id));
		if (!IsRecordUUID(id)) { ReplyToCommand(client, "[gokz.top] Supply a record UUID."); return Plugin_Handled; }
		Format(query, sizeof(query), "UPDATE jobs SET state=CASE WHEN canonical='' THEN 'record' ELSE 'accepted' END,next=0,attempts=0 WHERE id='%s' AND state IN ('rejected','auth')", id);
		Queue_SQL(query);
		ReplyToCommand(client, "[gokz.top] Retained job %s is ready to retry in its original environment.", id);
	}
	else
	{
		Queue_SQL("UPDATE jobs SET state=CASE WHEN canonical='' THEN 'record' ELSE 'accepted' END,next=0,attempts=0 WHERE state IN ('rejected','auth')");
		ReplyToCommand(client, "[gokz.top] Retained failed jobs are ready to retry in their original environment.");
	}
	return Plugin_Handled;
}

static int sCheckSerial[MAXPLAYERS + 1], sCheckPending[MAXPLAYERS + 1];
static bool sCheckModes[MAXPLAYERS + 1][4], sCheckAuth[MAXPLAYERS + 1], sCheckMap[MAXPLAYERS + 1], sCheckPlayer[MAXPLAYERS + 1];
static bool sCheckPlugins[MAXPLAYERS + 1], sCheckSettings[MAXPLAYERS + 1];

public Action Command_Check(int client, int args)
{
	if (client <= 0) return Command_Queue(client, args);
	int serial = GetClientSerial(client);
	if (sCheckSerial[client] == serial && sCheckPending[client] > 0) return Plugin_Handled;
	sCheckSerial[client] = serial;
	sCheckPending[client] = 0;
	for (int mode = 0; mode < 4; mode++) sCheckModes[client][mode] = false;
	sCheckAuth[client] = sCheckMap[client] = sCheckPlayer[client] = false;
	sCheckPlugins[client] = LibraryExists("gokz-anticheat") && LibraryExists("movementapi");
	sCheckSettings[client] = gFreshMap && ServerSettingsValid();
	JSON_Object body = Capture_Check(client, GOKZ_GetCourse(client));
	if (body == null)
	{
		PrintCheckResult(client);
		return Plugin_Handled;
	}
	char environment[512], key[256], url[768];
	GOKZTop_GetHTTPConfig(environment, sizeof(environment), key, sizeof(key));
	Format(url, sizeof(url), "%s/v1/records/check", environment);
	// Count requests before sending: unsupported NKZ is never queried on stock GOKZ.
	bool loaded[4];
	for (int mode = 0; mode < 4; mode++)
	{
		if (mode == 3 && FindPluginByFile("gokz-mode-noperfkz.smx") == null) continue;
		loaded[mode] = GOKZ_GetModeLoaded(mode);
		if (loaded[mode]) sCheckPending[client]++;
	}
	for (int mode = 0; mode < 4; mode++)
	{
		if (!loaded[mode]) continue;
		body.SetString("mode", gModeNames[mode]);
		body.SetInt("mode_version", GOKZ_GetModeVersion(mode));
		if (!SendRecordCheck(body, url, key, serial, mode, 0)) sCheckPending[client]--;
	}
	body.Cleanup();
	delete body;
	if (sCheckPending[client] == 0) PrintCheckResult(client);
	return Plugin_Handled;
}

public int Native_CheckRecordStart(Handle plugin, int numParams)
{
	int client = GetNativeCell(1);
	if (client < 1 || client > MaxClients || !IsClientInGame(client) || IsFakeClient(client)
		|| !gFreshMap || !ServerSettingsValid() || !ClientSettingsValid(client)
		|| GOKZ_GetCoreOption(client, Option_Style) != 0) return 0;

	char environment[512], key[256], url[768];
	GOKZTop_GetHTTPConfig(environment, sizeof(environment), key, sizeof(key));
	if (!environment[0] || !key[0]) return 0;
	JSON_Object body = Capture_Check(client, GetNativeCell(2), true);
	if (body == null) return 0;
	Format(url, sizeof(url), "%s/v1/records/check", environment);
	static int nextId;
	int id = ++nextId;
	bool sent = SendRecordCheck(body, url, key, GetClientSerial(client), GOKZ_GetCoreOption(client, Option_Mode), id);
	body.Cleanup();
	delete body;
	return sent ? id : 0;
}

static bool SendRecordCheck(JSON_Object body, const char[] url, const char[] key, int serial, int mode, int id)
{
	Handle request = SteamWorks_CreateHTTPRequest(k_EHTTPMethodPOST, url);
	if (request == null) return false;
	char payload[4096];
	json_encode(body, payload, sizeof(payload));
	DataPack context = new DataPack();
	context.WriteCell(serial);
	context.WriteCell(mode);
	context.WriteCell(id);
	SteamWorks_SetHTTPRequestHeaderValue(request, "X-Server-Group-Key", key);
	SteamWorks_SetHTTPRequestRawPostBody(request, "application/json", payload, strlen(payload));
	SteamWorks_SetHTTPRequestContextValue(request, context);
	SteamWorks_SetHTTPCallbacks(request, OnCheckComplete);
	SteamWorks_SetHTTPRequestAbsoluteTimeoutMS(request, 10000);
	if (SteamWorks_SendHTTPRequest(request)) return true;
	delete context;
	delete request;
	return false;
}

public void OnCheckComplete(Handle request, bool failure, bool successful, EHTTPStatusCode statusCode, DataPack context)
{
	context.Reset();
	int client = GetClientFromSerial(context.ReadCell());
	int mode = context.ReadCell();
	int id = context.ReadCell();
	delete context;
	if (client)
	{
		char response[4096];
		HTTP_ReadBody(request, response, sizeof(response));
		if (!id) PrintToConsole(client, "GOKZ.TOP | %s HTTP %d: %s", gModeNames[mode], statusCode, response);
		JSON_Object body = response[0] ? json_decode(response) : null;
		JSON_Object checks = body != null ? body.GetObject("checks") : null;
		bool eligible;
		if (!failure && successful && statusCode == k_EHTTPStatusCode200OK && checks != null)
		{
			bool auth = checks.GetBool("authentication") && checks.GetBool("server") && checks.GetBool("group");
			bool map = checks.GetBool("map") && checks.GetBool("course");
			bool player = checks.GetBool("player");
			bool supported = checks.GetBool("mode") && checks.GetBool("filter");
			eligible = auth && map && player && supported;
			if (!id)
			{
				sCheckAuth[client] = auth;
				sCheckMap[client] = map;
				sCheckPlayer[client] = player && ClientSettingsValid(client) && (!gRun[client] || gValid[client]);
				sCheckModes[client][mode] = supported;
			}
		}
		if (body != null) body.Cleanup();
		delete body;
		if (id)
		{
			Call_StartForward(gH_OnRecordCheck);
			Call_PushCell(client);
			Call_PushCell(id);
			Call_PushCell(eligible);
			Call_Finish();
		}
		else if (--sCheckPending[client] == 0) PrintCheckResult(client);
	}
	delete request;
}

static void PrintCheckResult(int client)
{
	GOKZ_PrintToChat(client, false, "%sRecords Availability Check", GOKZ_TOP_CHAT_PREFIX);
	GOKZ_PrintToChat(client, false, "%sAPI Key %s {grey}| Plugins %s {grey}| Settings %s {grey}| Map %s {grey}| You %s", GOKZ_TOP_CHAT_PREFIX,
		CheckMark(sCheckAuth[client]), CheckMark(sCheckPlugins[client]), CheckMark(sCheckSettings[client]), CheckMark(sCheckMap[client]), CheckMark(sCheckPlayer[client]));
	GOKZ_PrintToChat(client, false, "%s{purple}VNL %s {grey}| {purple}SKZ %s {grey}| {purple}KZT %s {grey}| {purple}NKZ %s", GOKZ_TOP_CHAT_PREFIX,
		CheckMark(sCheckModes[client][0]), CheckMark(sCheckModes[client][1]), CheckMark(sCheckModes[client][2]), CheckMark(sCheckModes[client][3]));
	DBResultSet queue = SQL_Query(gDB, "SELECT count(*) FROM jobs WHERE state NOT IN ('done','rejected')");
	if (queue != null && queue.FetchRow()) PrintToConsole(client, "GOKZ.TOP | Queued uploads: %d", queue.FetchInt(0));
	delete queue;
	PrintToConsole(client, "GOKZ.TOP | Fresh map: %s. Last upload: %s", gFreshMap ? "yes" : "no", gLastStatus);
}
