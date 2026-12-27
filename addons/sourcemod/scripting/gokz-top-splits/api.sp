// The order of GOKZ_OnTimerEnd_Post listeners depends on plugin load order.
// Keep the snapshot readable during the finish tick only. Do not query
// LocalDB here: its asynchronous row may not even exist yet.
public int Native_GetRunSplits(Handle plugin, int numParams)
{
	int client = GetNativeCell(1), course = GetNativeCell(2);
	int mode = GetNativeCell(3), style = GetNativeCell(4);
	float time = view_as<float>(GetNativeCell(5));
	int capacity = GetNativeCell(7);
	if (capacity < 1) return false;
	SetNativeString(6, "", capacity);
	if (client < 1 || client > MaxClients || !IsClientInGame(client) || course != 0
		|| !gCourseID || Layout_For(mode) != gRun[client].slot || mode != gRun[client].mode
		|| style != gRun[client].style || Timing_Resumed(client)) return false;

	if (!gRun[client].active && gRun[client].finishTick != GetGameTickCount()) return false;
	if (GOKZ_GetTimerRunning(client) || !GOKZ_GetValidTimer(client) || GOKZ_GetCourse(client) != course
		|| GOKZ_GetTime(client) != time || GOKZ_GetCoreOption(client, Option_Mode) != mode
		|| GOKZ_GetCoreOption(client, Option_Style) != style) return false;

	char payload[PAYLOAD_SIZE], fields[PAYLOAD_SIZE + 128];
	Records_Encode(client, payload, sizeof(payload));
	int length = FormatEx(fields, sizeof(fields), ",\"course_split_id\":\"%s\",\"split_times\":%s",
		gLayoutId[gRun[client].slot], payload);
	if (length >= capacity) return false;
	SetNativeString(6, fields, capacity);
	return true;
}
