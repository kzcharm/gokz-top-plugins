// Public statistics only. Never cache authenticated decisions or submissions.
#define TOP_READ_CAPACITY 32768
enum struct ReadWaiter
{
	PrivateForward callback;
	any context;
}
enum struct ReadGroup
{
	char path[768];
	int epoch;
	ArrayList waiters;
	bool fresh;
}
StringMap sResponses, sPending;
ArrayList sWaiting;
int sEpoch, sActive, sHits, sMisses, sJoined, sFailures;
bool sSleeping, sPumpScheduled;
GlobalForward sDiagnostics;
bool sStatusBusy;
int sLeaderboardEpoch;
int sEndpointEpoch;
void InvalidateStats(const char[] steam, bool records)
{
	InvalidateEntries(sResponses, steam, records);
	InvalidateEntries(sPending, steam, records);
}

void InvalidateEntries(StringMap entries, const char[] steam, bool records)
{
	StringMapSnapshot keys = entries.Snapshot();
	char path[768];
	for (int i; i < keys.Length; i++)
	{
		keys.GetKey(i, path, sizeof(path));
		if ((steam[0] && StrContains(path, steam) != -1) || (records && StrContains(path, "/records/rank?") != -1)
			|| (records && (StrContains(path, "/maps/wrs?") != -1 || StrContains(path, "/leaderboard?") != -1)))
			entries.Remove(path);
	}
	delete keys;
}

public int Native_InvalidateMap(Handle plugin, int params)
{
	char map[256], path[768];
	GetCurrentDisplayMap(map, sizeof(map));
	BuildTierPath(map, path, sizeof(path));
	sResponses.Remove(path);
	sPending.Remove(path);
	return 0;
}
int sStatusFailures, sStatusDue;
float sMaxCallback;

void InitService()
{
	sResponses = new StringMap();
	sPending = new StringMap();
	sWaiting = new ArrayList(sizeof(ReadGroup));
	sDiagnostics = new GlobalForward("GOKZTop_OnDiagnostics", ET_Ignore, Param_Cell, Param_String);
	RegAdminCmd("sm_topstatus", Command_TopStatus, ADMFLAG_ROOT,
		"GOKZ.TOP diagnostics. sm_topstatus [http|perf|queue|doctor|retry|reload|rooms]");
	gCV_APIBaseURL.AddChangeHook(OnEndpointChanged);
}

void ResetStatistics()
{
	sEpoch++;
	sLeaderboardEpoch++;
	sResponses.Clear();
	sPending.Clear();
	gSM_PBTime.Clear();
	gSM_PBPoints.Clear();
	gSM_PBDate.Clear();
	gSM_PBRevision.Clear();
	for (int i = 1; i <= MaxClients; i++)
	{
		ClearClientLeaderboardCache(i);
		ClearPendingPBFinishes(i);
		gI_LastSummaryMode[i] = -1;
	}
}

void InvalidateEndpointRequests()
{
	sEndpointEpoch++;
	sStatusBusy = false;
	sStatusFailures = sStatusDue = 0;
	// Discard the previous endpoint's registrations without sending disconnects
	// to the new endpoint. Rebuild live sessions after settings have settled.
	for (int client = 1; client <= MaxClients; client++)
	{
		if (gB_SessionActive[client]) ClearSession(client);
	}
}

public void OnEndpointChanged(ConVar cvar, const char[] oldValue, const char[] newValue)
{
	InvalidateEndpointRequests();
	RequestFrame(StartConnectedSessions);
	ResetStatistics();
	gI_TierMapSerial++;
	gI_CurrentMapTier = gI_NextTierRequest = 0;
	GlobalForward changed = new GlobalForward("GOKZTop_OnEndpointChanged", ET_Ignore);
	Call_StartForward(changed);
	Call_Finish();
	delete changed;
}

public void OnServerEnterHibernation() { sSleeping = true; }
public void OnServerExitHibernation()
{
	sSleeping = false;
	ScheduleReads();
}

public Action Command_TopStatus(int client, int args)
{
	char section[24];
	GetCmdArg(1, section, sizeof(section));
	if (StrEqual(section, "reload"))
	{
		LoadAPIKeyConfig();
		ApplyTopSettings();
		RetryPendingSessions();
	}
	else if (section[0] && !StrEqual(section, "perf") && !StrEqual(section, "http")
		&& !StrEqual(section, "queue") && !StrEqual(section, "doctor") && !StrEqual(section, "retry") && !StrEqual(section, "rooms"))
	{
		ReplyToCommand(client, "Usage: sm_topstatus [http|perf|queue|doctor|retry|reload|rooms]");
		return Plugin_Handled;
	}
	ReplyToCommand(client, "GOKZ.TOP %s | key=%s sleeping=%d status_failures=%d", GOKZ_TOP_VERSION, HasAPIKey() ? "configured" : "missing", sSleeping, sStatusFailures);
	ReplyToCommand(client, "Statistics | active=%d queued=%d hits=%d misses=%d joined=%d failures=%d max_callback_ms=%.3f",
		sActive, sWaiting.Length, sHits, sMisses, sJoined, sFailures, sMaxCallback * 1000.0);
	if (!section[0] || StrEqual(section, "doctor"))
	{
		static const char modules[][] = {"core", "servers", "records", "jumpstats", "profile", "maps", "replays", "board", "reviews", "ljroom"};
		for (int i; i < sizeof(modules); i++)
		{
			char file[64];
			FormatEx(file, sizeof(file), "gokz-top-%s.smx", modules[i]);
			Handle plugin = i == 0 ? GetMyHandle() : FindPluginByFile(file);
			if (i >= 6 && plugin == null) continue;
			ReplyToCommand(client, "%s | %s", file, i >= 6 ? "obsolete" : (plugin != null && GetPluginStatus(plugin) == Plugin_Running ? "running" : "inactive"));
		}
	}
	Call_StartForward(sDiagnostics);
	Call_PushCell(client);
	Call_PushString(section);
	Call_Finish();
	return Plugin_Handled;
}

public int Native_ReadStats(Handle plugin, int params)
{
	char path[768];
	GetNativeString(1, path, sizeof(path));
	if (StrContains(path, "/v1/") != 0) return false;
	return QueueRead(path, plugin, GetNativeFunction(2), GetNativeCell(3), GetNativeCell(4));
}

bool QueueRead(const char[] path, Handle plugin, Function callback, any context, bool fresh = false)
{
	ReadGroup group;
	bool join = !fresh && sPending.GetValue(path, group.waiters);
	if ((!join && sWaiting.Length >= 256) || (join && group.waiters.Length >= 128)) return false;
	ReadWaiter item;
	item.callback = new PrivateForward(ET_Ignore, Param_String, Param_Cell, Param_Cell);
	if (!item.callback.AddFunction(plugin, callback)) { delete item.callback; return false; }
	item.context = context;
	if (!join)
	{
		strcopy(group.path, sizeof(group.path), path);
		group.waiters = new ArrayList(sizeof(ReadWaiter));
		group.epoch = sEpoch;
		group.fresh = fresh;
		if (!fresh) sPending.SetValue(group.path, group.waiters);
		sWaiting.PushArray(group);
	}
	else sJoined++;
	group.waiters.PushArray(item);
	ScheduleReads();
	return true;
}

void ScheduleReads()
{
	if (sSleeping || sPumpScheduled || !sWaiting.Length || sActive >= 6) return;
	sPumpScheduled = true;
	RequestFrame(PumpReads);
}

public void PumpReads()
{
	sPumpScheduled = false;
	if (sSleeping || !sWaiting.Length || sActive >= 6) return;
	ReadGroup group;
	sWaiting.GetArray(0, group);
	sWaiting.Erase(0);
	static char body[TOP_READ_CAPACITY];
	if (!IsCurrentRead(group)) FinishRead(group, "", 0);
	else if (!group.fresh && sResponses.GetString(group.path, body, sizeof(body)))
	{
		sHits++;
		FinishRead(group, body, 200);
	}
	else
	{
		sMisses++;
		char url[1280];
		Handle request;
		if (BuildAPIURL(group.path, url, sizeof(url))) request = SteamWorks_CreateHTTPRequest(k_EHTTPMethodGET, url);
		ArrayList args = new ArrayList(sizeof(ReadGroup));
		args.PushArray(group);
		if (request != null)
		{
			SteamWorks_SetHTTPRequestContextValue(request, args);
			SteamWorks_SetHTTPCallbacks(request, StatsDone);
			SteamWorks_SetHTTPRequestHeaderValue(request, "Accept", "application/json");
			SteamWorks_SetHTTPRequestUserAgentInfo(request, GOKZ_TOP_USER_AGENT);
			SteamWorks_SetHTTPRequestAbsoluteTimeoutMS(request, gCV_RequestTimeout.IntValue * 1000);
		}
		if (request != null && SteamWorks_SendHTTPRequest(request)) sActive++;
		else { delete args; delete request; FinishRead(group, "", 0); }
	}
	ScheduleReads();
}

public void StatsDone(Handle request, bool failed, bool success, EHTTPStatusCode code, ArrayList args)
{
	sActive--;
	ReadGroup group;
	args.GetArray(0, group);
	delete args;
	static char body[TOP_READ_CAPACITY];
	body[0] = 0;
	int status = view_as<int>(code);
	if (!IsCurrentRead(group) || failed || !success) status = 0;
	if (status == 200)
	{
		if (!ReadHTTPResponseBody(request, body, sizeof(body))) status = 0;
		else
		{
			JSON_Object parsed = json_decode(body);
			if (parsed == null) status = 0;
			else
			{
				parsed.Cleanup(); delete parsed;
				if (!group.fresh && sResponses.Size < 2048) sResponses.SetString(group.path, body);
			}
		}
	}
	delete request;
	FinishRead(group, body, status);
	ScheduleReads();
}

bool IsCurrentRead(ReadGroup group)
{
	ArrayList owner;
	return group.epoch == sEpoch && (group.fresh || (sPending.GetValue(group.path, owner) && owner == group.waiters));
}

void FinishRead(ReadGroup group, const char[] body, int status)
{
	float start = GetEngineTime();
	if (!group.fresh && IsCurrentRead(group)) sPending.Remove(group.path);
	if (status != 200) sFailures++;
	ReadWaiter item;
	for (int i; i < group.waiters.Length; i++)
	{
		group.waiters.GetArray(i, item);
		Call_StartForward(item.callback);
		Call_PushString(body);
		Call_PushCell(status);
		Call_PushCell(item.context);
		Call_Finish();
		delete item.callback;
	}
	delete group.waiters;
	float duration = GetEngineTime() - start;
	if (duration > sMaxCallback) sMaxCallback = duration;
}
