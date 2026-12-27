#define CheckMark(%1) ((%1) ? "{green}✓" : "{darkred}X")


public Action Command_Queue(int client, int args)
{
	ReplyToCommand(client, "Records | retained=%d busy=%d sleeping=%d max_write_ms=%.3f", gDue.Size, gBusy, gSleeping, gWorstWrite * 1000.0);
	return Plugin_Handled;
}

public void GOKZTop_OnDiagnostics(int client, const char[] section)
{
	if (StrEqual(section, "retry"))
	{
		gAuthGeneration -= 2;
		gRejectGeneration -= 2;
	}
	else if (section[0] && !StrEqual(section, "queue") && !StrEqual(section, "perf") && !StrEqual(section, "doctor")) return;
	Command_Queue(client, 0);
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
	char environment[512], key[256], url[768];
	GOKZTop_GetHTTPConfig(environment, sizeof(environment), key, sizeof(key));
	JSON_Object body = GOKZTop_BuildAPIURL(environment, "/v1/records/check", url, sizeof(url))
		? Capture_Check(client, GOKZ_GetCourse(client)) : null;
	if (body == null)
	{
		PrintCheckResult(client);
		return Plugin_Handled;
	}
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
	if (!key[0] || !GOKZTop_BuildAPIURL(environment, "/v1/records/check", url, sizeof(url))) return 0;
	JSON_Object body = Capture_Check(client, GetNativeCell(2), true);
	if (body == null) return 0;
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
	PrintToConsole(client, "GOKZ.TOP | Retained jobs: %d", gDue.Size);
	PrintToConsole(client, "GOKZ.TOP | Fresh map: %s. Last upload: %s", gFreshMap ? "yes" : "no", gLastStatus);
}
