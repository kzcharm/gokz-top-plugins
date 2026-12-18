// A closed job file is published once. Claims and retries only rename that
// file. Only a worker that still owns its exact claim may remove a snapshot.
enum QueueKind
{
	Queue_Original = 1,
	Queue_Copy,
	Queue_Report
}

char gQueueDir[PLATFORM_MAX_PATH], gClaim[PLATFORM_MAX_PATH];
DirectoryListing gQueueListing;
int gQueueWake, gCompleted, gRejected;
bool gQueueDirty, gRetryPaused;
char gRecentJumps[64][128];
int gRecentIndex;

void QueueInit()
{
	FormatEx(gQueueDir, sizeof(gQueueDir), "%s/queue", gSpool);
	if (!DirExists(gQueueDir) && !CreateDirectory(gQueueDir, 448) && !DirExists(gQueueDir))
		SetFailState("Cannot create jump upload queue");
}

void JobPath(char[] path, int length, const char[] id, int attempts, int due, const char[] state)
{
	FormatEx(path, length, "%s/%s.%d.%d.%s", gQueueDir, id, attempts, due, state);
}

bool EnqueueJump(const char[] signature, const char[] id, bool copy, const JumpReplayUploadHeader header)
{
	// Repeated forwards must not publish the same save again after a claim.
	for (int i = 0; i < sizeof(gRecentJumps); i++)
	{
		if (StrEqual(gRecentJumps[i], signature)) return !copy;
	}
	if (!HoldReplay(header, id, copy)) return false;
	strcopy(gRecentJumps[gRecentIndex], sizeof(gRecentJumps[]), signature);
	gRecentIndex = (gRecentIndex + 1) % sizeof(gRecentJumps);
	return true;
}

// Format: kind byte, little-endian URL length, URL bytes, optional JSON.
// Never persist the server key. A temporary file is invisible to readers.
bool PublishJob(const char[] id, QueueKind kind, const char[] body)
{
	return PublishForEnvironment(id, kind, body, gEnvironment);
}

bool PublishForEnvironment(const char[] id, QueueKind kind, const char[] body, const char[] environment)
{
	if (!IsJumpID(id) || !environment[0]) return false;
	char path[PLATFORM_MAX_PATH], temp[PLATFORM_MAX_PATH], nonce[UUID_STRING_LENGTH];
	JobPath(path, sizeof(path), id, 0, 0, "pending");
	UUID_GenerateV7(nonce, sizeof(nonce));
	FormatEx(temp, sizeof(temp), "%s/%s.part", gQueueDir, nonce);
	File file = OpenFile(temp, "wb");
	bool ok = file != null && WriteJobHeader(file, view_as<int>(kind), environment) && (!body[0] || file.WriteString(body, false))
		&& file.Position == 3 + strlen(environment) + strlen(body);
	delete file;
	if (!ok || !RenameFile(path, temp))
	{
		if (FileExists(temp)) DeleteFile(temp);
		LogError("[gokz-top-jumpstats] Cannot publish job %s", id);
		return false;
	}
	if (gQueueListing != null) gQueueDirty = true;
	gNextPoll = 0;
	return true;
}

bool ReadJob(const char[] path, const char[] id)
{
	File file = OpenFile(path, "rb");
	if (file == null) return false;
	int kind;
	char environment[512];
	bool ok = ReadJobHeader(file, kind, environment, sizeof(environment));
	if (!ok || !StrEqual(environment, gEnvironment))
	{
		delete file;
		return false;
	}
	int bytes = FileSize(path) - file.Position;
	gReporting = kind == view_as<int>(Queue_Report);
	gOwnsCopy = kind == view_as<int>(Queue_Copy);
	gActivePath[0] = '\0';
	if (gReporting)
	{
		ok = bytes > 0 && bytes < sizeof(gReportBody) && file.ReadString(gReportBody, sizeof(gReportBody), bytes) == bytes;
		if (ok) gReportBody[bytes] = '\0';
	}
	else if (bytes != 0) ok = false;
	else if (gOwnsCopy) FormatEx(gActivePath, sizeof(gActivePath), "%s/%s.replay", gSpool, id);
	else if (kind == view_as<int>(Queue_Original))
		BuildPath(Path_SM, gActivePath, sizeof(gActivePath), "%s/%s.replay", RP_DIRECTORY_JUMPS, id);
	else ok = false;
	delete file;
	return ok;
}

// Two Windows workers can open the same source before either rename finishes.
// Serialize local transitions with mkdir. Never hold this lock across HTTP.
bool LockJob(const char[] id, char[] lock, int length)
{
	FormatEx(lock, length, "%s/%s.lock", gQueueDir, id);
	if (CreateDirectory(lock, 448)) return true;
	int changed = GetFileTime(lock, FileTime_LastChange);
	if (changed > 0 && GetTime() - changed > 60) RemoveDir(lock);
	return false;
}

bool TryClaim(const char[] name)
{
	char fields[4][UUID_STRING_LENGTH];
	if (ExplodeString(name, ".", fields, sizeof(fields), sizeof(fields[])) != 4 || !IsJumpID(fields[0])) return false;
	int attempts, due;
	if (StringToIntEx(fields[1], attempts) != strlen(fields[1]) || StringToIntEx(fields[2], due) != strlen(fields[2])
		|| attempts < 0 || due < 0 || attempts > 1000000) return false;
	bool paused = StrEqual(fields[3], "auth") || StrEqual(fields[3], "exhausted");
	if (paused && !gRetryPaused) return false;
	if (!paused && !StrEqual(fields[3], "pending") && !StrEqual(fields[3], "claimed")) return false;
	int now = GetTime();
	if (due > now)
	{
		if (due < gQueueWake) gQueueWake = due;
		return false;
	}
	char path[PLATFORM_MAX_PATH], lock[PLATFORM_MAX_PATH];
	FormatEx(path, sizeof(path), "%s/%s", gQueueDir, name);
	if (!LockJob(fields[0], lock, sizeof(lock))) return false;
	if (!ReadJob(path, fields[0]))
	{
		RemoveDir(lock);
		return false;
	}
	int timeout = gCV_RequestTimeout == null ? 10 : gCV_RequestTimeout.IntValue;
	gAttempts = paused ? 1 : attempts + 1;
	JobPath(gClaim, sizeof(gClaim), fields[0], gAttempts, now + 2 * timeout + 15, "claimed");
	bool claimed = RenameFile(gClaim, path);
	RemoveDir(lock);
	if (!claimed) return false;
	strcopy(gActiveID, sizeof(gActiveID), fields[0]);
	strcopy(gActiveEnvironment, sizeof(gActiveEnvironment), gEnvironment);
	gBusy = true;
	return true;
}

void QueueTick()
{
	if (gQueueListing == null)
	{
		gQueueListing = OpenDirectory(gQueueDir);
		gQueueWake = GetTime() + 30;
		if (gQueueListing == null)
		{
			gNextPoll = gQueueWake;
			LogError("[gokz-top-jumpstats] Unable to open queue directory");
			return;
		}
	}
	// Only unfinished jobs live here. Never enumerate player replay folders.
	char name[128];
	FileType type;
	for (int i = 0; i < 8; i++)
	{
		if (!gQueueListing.GetNext(name, sizeof(name), type))
		{
			delete gQueueListing;
			gNextPoll = gQueueDirty ? 0 : gQueueWake;
			gQueueDirty = false;
			gRetryPaused = false;
			return;
		}
		if (type == FileType_File && TryClaim(name))
		{
			SendClaimedJob();
			return;
		}
	}
}

void ReleaseClaim(const char[] state, int due)
{
	gBusy = false;
	char target[PLATFORM_MAX_PATH], lock[PLATFORM_MAX_PATH];
	if (!LockJob(gActiveID, lock, sizeof(lock))) return;
	JobPath(target, sizeof(target), gActiveID, gAttempts, due, state);
	if (!RenameFile(target, gClaim) && FileExists(gClaim))
		LogError("[gokz-top-jumpstats] Cannot reschedule %s", gActiveID);
	RemoveDir(lock);
	if (due && due < gQueueWake) gQueueWake = due;
}

void CompleteClaim(bool accepted)
{
	gBusy = false;
	char lock[PLATFORM_MAX_PATH];
	if (!LockJob(gActiveID, lock, sizeof(lock))) return;
	if (DeleteFile(gClaim))
	{
		if (accepted) gCompleted++;
		else gRejected++;
		if (gOwnsCopy && FileExists(gActivePath) && !DeleteFile(gActivePath))
			LogError("[gokz-top-jumpstats] Cannot remove private snapshot %s", gActiveID);
	}
	else if (FileExists(gClaim)) LogError("[gokz-top-jumpstats] Cannot retire job %s", gActiveID);
	RemoveDir(lock);
}

public void GOKZTop_OnDiagnostics(int client, const char[] section)
{
	if (StrEqual(section, "retry")) CommandRetry(client, 0);
	else if (section[0] && !StrEqual(section, "queue") && !StrEqual(section, "doctor")) return;
	CommandStatus(client, 0);
}

public Action CommandRetry(int client, int args)
{
	delete gQueueListing;
	gRetryPaused = true;
	gNextPoll = 0;
	ReplyToCommand(client, "Scheduled a retry of paused jump uploads for the configured API.");
	return Plugin_Handled;
}

public Action CommandStatus(int client, int args)
{
	ReplyToCommand(client, "Jump replays: configured=%d source=%s queue=files busy=%d sleeping=%d accepted=%d rejected=%d pairing=%d",
		gKey[0] != '\0', LibraryExists("gokz-replays-jump-saved") ? "save" : "PB", gBusy, gHibernating, gCompleted, gRejected,
		gPendingLandings == null ? 0 : gPendingLandings.Length);
	return Plugin_Handled;
}
