// Use the recorder's display name for both live and recovered jobs. An older
// Workshop map may no longer be installed when a server recovers its queue.
void ReplayMapName(char[] map, int capacity)
{
	ReplaceString(map, capacity, "\\", "/");
	if (StrContains(map, "workshop/", false) == 0 && !GetMapDisplayName(map, map, capacity))
	{
		int start = FindCharInString(map, '/', true) + 1;
		String_ToLower(map[start], map, capacity);
	}
	else String_ToLower(map, map, capacity);
}

void RunReplayPath(const RecordJob job, char[] path, int capacity)
{
	JSON_Object body = json_decode(job.payload);
	if (body == null) return;
	char map[PLATFORM_MAX_PATH];
	body.GetString("map_name", map, sizeof(map));
	body.Cleanup(); delete body;
	ReplayMapName(map, sizeof(map));
	BuildPath(Path_SM, path, capacity, "%s/%s/%s.%s", RP_DIRECTORY_RUNS, map, job.id, RP_FILE_EXTENSION);
}

bool RegisterReplay(const char[] id, const char[] source)
{
	if (!source[0] || !FileExists(source)) return false;
	RecordJob job;
	if (!JobRead(id, job) || job.replayDone) return false;
	if (job.replay[0] && FileExists(job.replay))
	{
		if (!StrEqual(job.replay, source)) return false;
		if (gReplayDelays.Remove(id)) gDue.SetValue(id, 0);
		return true;
	}
	strcopy(job.replay, sizeof(job.replay), source);
	job.due = 0;
	return SaveJob(job);
}

// AXEKZ publishes immutable files for ordinary runs under this UUID forward.
public void GOKZ_RP_OnRelayReplaySaved(const char[] runID, const char[] filePath)
{
	RecordJob job;
	if (!JobRead(runID, job) || job.relay || job.replayDone) return;
	char expected[PLATFORM_MAX_PATH];
	RunReplayPath(job, expected, sizeof(expected));
	if (StrEqual(filePath, expected)) RegisterReplay(runID, filePath);
}

enum struct StockRun
{
	char steam[32];
	char map[PLATFORM_MAX_PATH];
	char time[32];
	int mode;
	int course;
	int teleports;
}

// Use the saved player identity, since the client may have left or restarted.
bool ReadStockRun(const char[] path, StockRun run)
{
	File file = OpenFile(path, "rb");
	if (file == null) return false;
	int value, account, time;
	bool valid = file.ReadInt32(value) && value == RP_MAGIC_NUMBER
		&& file.ReadInt8(value) && value == RP_FORMAT_VERSION
		&& file.ReadInt8(value) && value == ReplayType_Run
		&& file.ReadUint8(value) && file.Seek(value, SEEK_CUR) // GOKZ version
		&& file.ReadUint8(value) && value > 0 && value < sizeof(StockRun::map)
		&& file.ReadString(run.map, sizeof(StockRun::map), value) == value;
	if (valid)
	{
		run.map[value] = '\0';
		valid = file.Seek(12, SEEK_CUR) && file.ReadUint8(value) && file.Seek(value, SEEK_CUR) // BSP, IP, timestamp, alias
			&& file.ReadInt32(account) && account > 0
			&& file.ReadInt8(run.mode) && run.mode >= 0 && run.mode <= 3
			&& file.ReadInt8(value) && value == 0 && file.Seek(24, SEEK_CUR) // normal style, settings and equipment
			&& file.ReadInt32(time) && file.ReadUint8(run.course) && file.ReadInt32(run.teleports);
	}
	delete file;
	if (!valid) return false;
	FormatEx(run.steam, sizeof(StockRun::steam), "STEAM_1:%d:%d", account & 1, account / 2);
	Capture_FormatGlobalTime(view_as<float>(time), run.time, sizeof(StockRun::time));
	return true;
}

bool MatchesStockRun(const RecordJob job, const StockRun run)
{
	if (strlen(job.steam) <= 8 || !StrEqual(job.steam[8], run.steam[8])) return false;
	JSON_Object body = json_decode(job.payload);
	if (body == null) return false;
	char map[PLATFORM_MAX_PATH], mode[16], time[32];
	body.GetString("map_name", map, sizeof(map));
	body.GetString("mode", mode, sizeof(mode));
	body.GetString("time", time, sizeof(time));
	ReplayMapName(map, sizeof(map));
	bool matches = StrEqual(map, run.map, false) && StrEqual(mode, gModeNames[run.mode])
		&& body.GetInt("stage") == run.course && body.GetInt("teleports") == run.teleports && StrEqual(time, run.time);
	body.Cleanup(); delete body;
	return matches;
}

void RemoveRunSnapshot(const char[] id)
{
	char path[PLATFORM_MAX_PATH];
	FormatEx(path, sizeof(path), "%s/%s.snapshot", gSpool, id);
	if (FileExists(path) && !DeleteFile(path)) LogError("Cannot remove private replay snapshot %s", id);
}

bool SaveRunSnapshot(RecordJob job, const char[] source)
{
	char path[PLATFORM_MAX_PATH];
	FormatEx(path, sizeof(path), "%s/%s.snapshot", gSpool, job.id);
	StockRun saved;
	// Publication may have completed just before a crash interrupted SaveJob.
	if (!FileExists(path))
	{
		if (!source[0]) return false;
		// A pre-upgrade stock path may already contain another player's PB.
		if (job.replay[0] && (!ReadStockRun(source, saved) || !MatchesStockRun(job, saved))) return false;
		if (!SnapshotLegacy(source, path, 0x7fffffff)) return false;
	}
	// Another instance can also replace a stock file between matching and copying.
	if (!ReadStockRun(path, saved) || !MatchesStockRun(job, saved))
	{
		RemoveRunSnapshot(job.id);
		return false;
	}
	strcopy(job.replay, sizeof(job.replay), path);
	job.due = 0;
	return SaveJob(job);
}

// Pre-upgrade jobs can still point directly at reusable stock filenames.
bool NeedsRunSnapshot(const RecordJob job)
{
	if (job.relay) return false;
	char path[PLATFORM_MAX_PATH];
	BuildPath(Path_SM, path, sizeof(path), "%s/", RP_DIRECTORY_RUNS_TEMP);
	if (StrContains(job.replay, path) == 0) return true;
	BuildPath(Path_SM, path, sizeof(path), "%s/", RP_DIRECTORY_RUNS);
	if (StrContains(job.replay, path) != 0) return false;
	RunReplayPath(job, path, sizeof(path));
	return !StrEqual(job.replay, path);
}

public Action GOKZ_RP_OnReplaySaved(int client, int replayType, const char[] map, int course, int timeType, float time, const char[] filePath, bool tempReplay)
{
	if (replayType != ReplayType_Run) return Plugin_Continue;
	StockRun run;
	char finish[32];
	Capture_FormatGlobalTime(time, finish, sizeof(finish));
	if (!ReadStockRun(filePath, run) || !StrEqual(run.map, map, false) || run.course != course || !StrEqual(run.time, finish)) return Plugin_Continue;
	int matches;
	char match[37];
	ArrayList jobs = PlayerJobs(run.steam);
	if (jobs == null) return Plugin_Continue;
	RecordJob job;
	for (int index; index < jobs.Length; index++)
	{
		char id[37];
		jobs.GetString(index, id, sizeof(id));
		if (!JobRead(id, job) || job.relay || job.replay[0] || job.replayDone || StrEqual(job.state, "rejected")) continue;
		if (MatchesStockRun(job, run))
		{
			matches++; strcopy(match, sizeof(match), id);
		}
	}
	if (matches == 1 && JobRead(match, job))
	{
		char expected[PLATFORM_MAX_PATH];
		RunReplayPath(job, expected, sizeof(expected));
		if (!tempReplay && StrEqual(filePath, expected)) RegisterReplay(match, filePath);
		else if (!SaveRunSnapshot(job, filePath)) LogError("Cannot retain stock replay for %s", match);
	}
	else if (matches > 1) LogError("Replay matches multiple captured finishes; preserved metadata requires operator review");
	// The recorder still owns temporary originals, even when other plugins use them.
	return Plugin_Continue;
}

void RecoverReplay(RecordJob job)
{
	if (!job.relay && SaveRunSnapshot(job, "")) return;
	char path[PLATFORM_MAX_PATH];
	RunReplayPath(job, path, sizeof(path));
	if (RegisterReplay(job.id, path)) JobRead(job.id, job);
}
