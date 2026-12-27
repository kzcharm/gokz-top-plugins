// Files are private to the server that captured the run. Only the small
// scheduling index stays resident. Payloads are loaded on demand.
enum struct RecordJob
{
	int version;
	int generation;
	char id[37];
	char environment[512];
	char server[37];
	char steam[32];
	char state[32];
	char payload[4096];
	char canonical[37];
	char replay[PLATFORM_MAX_PATH];
	int attempts;
	int due;
	int upstream;
	bool eligible;
	bool replayDone;
	bool relay;
	char error[256];
}

StringMap gDue, gOwners, gReplayDelays;

ArrayList PlayerJobs(const char[] steam)
{
	ArrayList jobs;
	if (strlen(steam) > 8) gOwners.GetValue(steam[8], jobs);
	return jobs;
}
ArrayList gIDs;
DirectoryListing gRecovery;
int gCursor;
// Negative due values identify paused jobs. Advancing the generation lets
// the normal bounded worker retry them without a synchronous directory scan.
int gAuthGeneration = -1, gRejectGeneration = -2;
bool gSleeping;
float gWorstWrite;

void Queue_Init()
{
	gOwners = new StringMap();
	gDue = new StringMap();
	gReplayDelays = new StringMap();
	gIDs = new ArrayList(ByteCountToCells(37));
	char path[PLATFORM_MAX_PATH];
	FormatEx(path, sizeof(path), "%s/v2-%d", gSpool, FindConVar("hostport").IntValue);
	strcopy(gSpool, sizeof(gSpool), path);
	if (!DirExists(path) && !CreateDirectory(path, 448) && !DirExists(path))
		SetFailState("Cannot create record queue");
	gRecovery = OpenDirectory(path);
	if (gRecovery == null) SetFailState("Cannot open record queue");
}

bool JobRead(const char[] id, RecordJob job)
{
	if (!IsRecordUUID(id)) return false;
	char path[PLATFORM_MAX_PATH];
	RecordJob candidate;
	int best;
	for (int slot; slot < 2; slot++)
	{
		FormatEx(path, sizeof(path), "%s/%s.%d", gSpool, id, slot);
		if (!FileExists(path)) continue;
		File file = OpenFile(path, "rb");
		int kind;
		char environment[512];
		bool ok = file != null && ReadJobHeader(file, kind, environment, sizeof(environment))
			&& kind == TOP_QUEUE_RUN && file.Read(candidate, sizeof(RecordJob), 4) == sizeof(RecordJob)
			&& StrEqual(environment, candidate.environment);
		delete file;
		if (!ok || candidate.version != 2 || !StrEqual(candidate.id, id))
		{
			LogError("Invalid record queue file %s", path);
			continue;
		}
		if (candidate.generation > best)
		{
			best = candidate.generation;
			job = candidate;
		}
	}
	return best > 0;
}

void IndexJob(const RecordJob job)
{
	if (!job.relay && strlen(job.steam) > 8)
	{
		ArrayList jobs = PlayerJobs(job.steam);
		if (jobs == null)
		{
			jobs = new ArrayList(ByteCountToCells(37));
			gOwners.SetValue(job.steam[8], jobs);
		}
		if (jobs.FindString(job.id) == -1) jobs.PushString(job.id);
	}
	int old;
	if (!gDue.GetValue(job.id, old)) gIDs.PushString(job.id);
	gReplayDelays.Remove(job.id);
	gDue.SetValue(job.id, StrEqual(job.state, "auth") ? gAuthGeneration : (StrEqual(job.state, "rejected") ? gRejectGeneration : job.due));
}

// Missing evidence is a scheduling concern. Keep the durable accepted job
// intact and wake it on registration, or periodically if a callback was lost.
void DeferMissingReplay(const char[] id)
{
	int delay;
	delay = gReplayDelays.GetValue(id, delay) ? delay * 2 : 30;
	if (delay > 900) delay = 900;
	gReplayDelays.SetValue(id, delay);
	gDue.SetValue(id, GetTime() + delay);
}

// Publish to the other slot so the last complete generation survives a crash,
// including on Windows where RenameFile cannot replace an existing file.
bool SaveJob(RecordJob job)
{
	if (!IsRecordUUID(job.id)) return false;
	float start = GetEngineTime();
	char path[PLATFORM_MAX_PATH], part[PLATFORM_MAX_PATH];
	job.version = 2;
	job.generation++;
	FormatEx(path, sizeof(path), "%s/%s.%d", gSpool, job.id, job.generation % 2);
	FormatEx(part, sizeof(part), "%s.part", path);
	File file = OpenFile(part, "wb");
	bool ok = file != null && WriteJobHeader(file, TOP_QUEUE_RUN, job.environment)
		&& file.Write(job, sizeof(RecordJob), 4) && file.Flush();
	delete file;
	if (!ok || (FileExists(path) && !DeleteFile(path)) || !RenameFile(path, part))
	{
		job.generation--;
		LogError("Cannot persist record %s", job.id);
		return false;
	}
	IndexJob(job);
	float elapsed = GetEngineTime() - start;
	if (elapsed > gWorstWrite) gWorstWrite = elapsed;
	return true;
}

void DropJob(const char[] id)
{
	RecordJob job;
	if (!JobRead(id, job)) return;
	char path[PLATFORM_MAX_PATH];
	for (int i = 1; i >= 0; i--)
	{
		FormatEx(path, sizeof(path), "%s/%s.%d", gSpool, id, (job.generation + i) % 2);
		if (FileExists(path) && !DeleteFile(path)) return;
	}
	gDue.Remove(id);
	gReplayDelays.Remove(id);
	RemoveRunSnapshot(id);
	ArrayList jobs = PlayerJobs(job.steam);
	if (jobs == null) return;
	int index = jobs.FindString(id);
	if (index != -1) jobs.Erase(index);
	if (!jobs.Length)
	{
		gOwners.Remove(job.steam[8]);
		delete jobs;
	}
}

void RecoverJobs()
{
	char name[PLATFORM_MAX_PATH];
	for (int i; gRecovery != null && i < 8; i++)
	{
		if (!gRecovery.GetNext(name, sizeof(name))) { delete gRecovery; break; }
		if (strlen(name) != 38 || name[36] != '.' || (name[37] != '0' && name[37] != '1')) continue;
		name[36] = 0;
		int due;
		RecordJob job;
		if (!gDue.GetValue(name, due) && JobRead(name, job))
		{
			IndexJob(job);
			// A recovered auth pause predates this process. Retry once with the
			// first matching live credentials regardless of key loading order.
			if (StrEqual(job.state, "auth")) gDue.SetValue(name, 0);
		}
	}
}

bool Queue_Insert(const char[] id, const char[] environment, const char[] server, const char[] payload, const char[] steam2, bool relay = false)
{
	if (!IsRecordUUID(id)) return false;
	RecordJob job;
	if (JobRead(id, job))
		return StrEqual(job.environment, environment) && StrEqual(job.server, server)
			&& StrEqual(job.payload, payload) && StrEqual(job.steam, steam2) && job.relay == relay;
	RecordFilterDecision decision = Eligibility_Payload(environment, payload);
	if (decision == RecordFilters_Unsupported) return true;
	strcopy(job.id, sizeof(job.id), id);
	strcopy(job.environment, sizeof(job.environment), environment);
	strcopy(job.server, sizeof(job.server), server);
	strcopy(job.payload, sizeof(job.payload), payload);
	strcopy(job.steam, sizeof(job.steam), steam2);
	strcopy(job.state, sizeof(job.state), decision == RecordFilters_Unknown ? "filters" : "record");
	job.relay = relay;
	return SaveJob(job);
}

void Queue_State(const char[] id, const char[] state, int next, const char[] error = "")
{
	RecordJob job;
	if (!JobRead(id, job)) return;
	strcopy(job.state, sizeof(job.state), state);
	strcopy(job.error, sizeof(job.error), error);
	job.due = next;
	// Keep a short window for GlobalAPI to return after TOP acceptance.
	if (StrEqual(state, "done")) job.due = GetTime() + 300;
	SaveJob(job);
}

bool NextJob(const char[] environment, const char[] server, const char[] legacy, RecordJob job)
{
	char id[37];
	int due;
	int count = gIDs.Length;
	for (int i; i < count && i < 32 && gIDs.Length; i++)
	{
		if (gCursor >= gIDs.Length) gCursor = 0;
		gIDs.GetString(gCursor, id, sizeof(id));
		if (!gDue.GetValue(id, due)) { gIDs.SwapAt(gCursor, gIDs.Length - 1); gIDs.Erase(gIDs.Length - 1); continue; }
		gCursor++;
		if (due == gAuthGeneration || due == gRejectGeneration || due > GetTime()) continue;
		if (!JobRead(id, job)) { gDue.SetValue(id, gRejectGeneration); return false; }
		if (!StrEqual(job.environment, environment) || (!StrEqual(job.server, server) && (!legacy[0] || !StrEqual(job.server, legacy))))
		{
			gDue.SetValue(id, GetTime() + 60);
			return false;
		}
		if (StrEqual(job.state, "auth") || StrEqual(job.state, "rejected"))
		{
			strcopy(job.state, sizeof(job.state), job.canonical[0] ? "accepted" : "record");
			job.attempts = job.due = 0;
			if (!SaveJob(job)) return false;
		}
		if (StrEqual(job.state, "done")) { DropJob(id); return false; }
		if (job.eligible && !job.replayDone && (!job.replay[0] || !FileExists(job.replay))) RecoverReplay(job);
		return true;
	}
	return false;
}

public void OnServerEnterHibernation() { gSleeping = true; }
public void OnServerExitHibernation() { gSleeping = false; }

public Action Timer_Worker(Handle timer)
{
	if (gSleeping || !gRecordsEnabled.BoolValue) return Plugin_Continue;
	RecoverJobs();
	Eligibility_PrefetchCurrent();
	for (int client = 1; client <= MaxClients; client++)
	{
		if (!IsClientInGame(client) || IsFakeClient(client)) continue;
		QueryClientSettings(client);
		if (gRun[client] && (!GOKZ_GetValidTimer(client) || !ServerSettingsValid())) gValid[client] = false;
	}
	if (!gBusy) HTTP_Next();
	return Plugin_Continue;
}

bool IsRecordUUID(const char[] value)
{
	if (strlen(value) != 36) return false;
	for (int i = 0; i < 36; i++)
	{
		if (i == 8 || i == 13 || i == 18 || i == 23)
		{
			if (value[i] != '-') return false;
		}
		else if (!((value[i] >= '0' && value[i] <= '9') || (value[i] >= 'a' && value[i] <= 'f') || (value[i] >= 'A' && value[i] <= 'F'))) return false;
	}
	return true;
}
