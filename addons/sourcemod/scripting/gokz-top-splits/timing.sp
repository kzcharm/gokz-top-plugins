bool Timing_Resumed(int client)
{
	return GetFeatureStatus(FeatureType_Native, "GOKZ_Relay_IsResumed") == FeatureStatus_Available
		&& GOKZ_Relay_IsResumed(client);
}

void Split_Cancel(int client)
{
	gRun[client].active = false;
	gRun[client].finishTick = -1;
	Detect_Reset(client);
}

bool Split_IsTiming(int client)
{
	return gRun[client].active && GOKZ_GetTimerRunning(client) && GOKZ_GetValidTimer(client)
		&& IsPlayerAlive(client) && !GOKZ_GetPaused(client);
}

int Split_Next(int client)
{
	return gRun[client].next;
}

int Split_Count(int client)
{
	return gCount[gRun[client].slot];
}

void Split_Get(int client, int index, SplitMarker mark)
{
	mark = gMarks[gRun[client].slot][index];
}

public void GOKZ_OnTimerStart_Post(int client, int course)
{
	Split_Cancel(client);
	Split_ClearHud(client);
	if (course != 0 || !gCourseID || IsFakeClient(client) || Timing_Resumed(client)) return;
	int mode = GOKZ_GetCoreOption(client, Option_Mode);
	int slot = Layout_For(mode);
	if (slot == -1) return;
	gRun[client].active = true;
	gRun[client].serial++;
	gRun[client].slot = slot;
	gRun[client].mode = mode;
	gRun[client].style = GOKZ_GetCoreOption(client, Option_Style);
	gRun[client].next = 0;
	for (int i = 0; i <= gCount[slot]; i++) gRun[client].arrival[i] = SPLIT_MISSING;
	PB_Begin(client);
	Records_Begin(client);
}

void Split_Hit(int client, int index, int ms)
{
	int next = gRun[client].next;
	if (!Split_IsTiming(client) || index < next || index >= Split_Count(client) || ms < 0) return;
	if (next > 0 && ms <= gRun[client].arrival[next - 1]) return;
	// A later shared boundary can resume cumulative comparisons after a skip.
	gRun[client].arrival[index] = ms;
	gRun[client].next = index + 1;
	Sound_Play(client);
	PB_Show(client, index, ms);
}

public void GOKZ_OnTimerEnd_Post(int client, int course, float time, int teleportsUsed)
{
	if (!gRun[client].active) return;
	if (!course && !Timing_Resumed(client) && gRun[client].mode == GOKZ_GetCoreOption(client, Option_Mode)
		&& gRun[client].style == GOKZ_GetCoreOption(client, Option_Style))
	{
		int ms = GOKZ_DB_TimeFloatToInt(time);
		int finish = Split_Count(client);
		gRun[client].arrival[finish] = ms;
		PB_Show(client, finish, ms);
		Records_End(client, ms, teleportsUsed);
		Split_Cancel(client);
		// The records plugin may receive this same forward after us.
		gRun[client].finishTick = GetGameTickCount();
		return;
	}
	Split_Cancel(client);
}
