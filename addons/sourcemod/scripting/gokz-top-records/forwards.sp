void Call_OnRecordAccepted(const char[] id, const char[] canonical)
{
	RecordJob job;
	if (!JobRead(id, job)) return;
	char environment[512], payload[4096];
	strcopy(environment, sizeof(environment), job.environment);
	strcopy(payload, sizeof(payload), job.payload);
	JSON_Object run = json_decode(payload);
	if (run == null) return;
	char steam[32], map[PLATFORM_MAX_PATH], modeName[8], time[32];
	run.GetString("steamid64", steam, sizeof(steam));
	run.GetString("map_name", map, sizeof(map));
	run.GetString("mode", modeName, sizeof(modeName));
	run.GetString("time", time, sizeof(time));
	int mode = -1;
	for (int index = 0; index < 4; index++)
	{
		if (StrEqual(gModeNames[index], modeName)) mode = index;
	}
	if (mode != -1)
	{
		Call_StartForward(gH_OnRecordAccepted);
		Call_PushString(environment);
		Call_PushString(steam);
		Call_PushString(map);
		Call_PushCell(run.GetInt("stage"));
		Call_PushCell(mode);
		Call_PushFloat(StringToFloat(time));
		Call_PushCell(run.GetInt("teleports"));
		Call_PushString(canonical);
		Call_Finish();
	}
	run.Cleanup();
	delete run;
}
