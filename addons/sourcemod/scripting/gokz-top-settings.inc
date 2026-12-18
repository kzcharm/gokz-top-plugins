// Only public, standard-plugin settings belong here. In particular, never
// execute arbitrary cfg commands or copy the protected API key.
#define TOP_CONFIG_DIR "cfg/sourcemod/gokz-top"
#define TOP_SETTINGS_MARKER "// GOKZ.TOP legacy import complete (v2)"

char sTopSettings[][] =
{
	"gokz_top_api_base_url", "gokz_top_request_timeout", "gokz_top_retry_count",
	"gokz_top_retry_delay", "gokz_top_debug", "gokz_top_servers_push_interval",
	"gokz_top_records_server_id", "gokz_top_records_spool_gib", "gokz_top_records_replay_timeout",
	"gokz_top_servers_enabled", "gokz_top_records_enabled", "gokz_top_jumpstats_enabled",
	"gokz_top_profile_overlay", "gokz_top_reviews_enabled", "gokz_top_reviews_reminder",
	"gokz_top_ljroom_enabled"
};

static void ParseTopSetting(const char[] command, StringMap values)
{
	char name[96], value[1024];
	int next = BreakString(command, name, sizeof(name));
	if (next < 0) return;
	if (StrEqual(name, "sm_cvar", false))
	{
		int offset = BreakString(command[next], name, sizeof(name));
		if (offset < 0) return;
		next += offset;
	}
	for (int i; i < sizeof(sTopSettings); i++)
	{
		if (!StrEqual(name, sTopSettings[i], false)) continue;
		BreakString(command[next], value, sizeof(value));
		if ((value[0] || StrEqual(command[next], "\"\"")) && StrContains(value, "\"") == -1)
			values.SetString(sTopSettings[i], value);
		return;
	}
}

stock bool ReadTopSettings(const char[] path, StringMap values, bool &complete)
{
	if (!FileExists(path)) return true;
	File input = OpenFile(path, "r");
	if (input == null) return false;
	char line[2048];
	while (input.ReadLine(line, sizeof(line)))
	{
		if (strlen(line) == sizeof(line) - 1 && StrContains(line, "\n") == -1)
		{
			delete input;
			return false;
		}
		TrimString(line);
		if (StrEqual(line, TOP_SETTINGS_MARKER)) complete = true;
		int start = StrContains(line, "\xEF\xBB\xBF") == 0 ? 3 : 0;
		bool quoted;
		for (int i = start; ; i++)
		{
			if (line[i] == '"') quoted = !quoted;
			bool comment = !quoted && line[i] == '/' && line[i+1] == '/'
				&& (i == start || IsCharSpace(line[i-1]));
			if (line[i] && !comment && (quoted || line[i] != ';')) continue;
			bool stop = comment || !line[i];
			line[i] = 0;
			TrimString(line[start]);
			if (!quoted && line[start]) ParseTopSetting(line[start], values);
			if (stop) break;
			start = i + 1;
		}
	}
	bool ok = input.EndOfFile();
	delete input;
	return ok;
}

// Apply synchronously before any module starts HTTP work, including late loads.
stock void ApplyTopSettings(const char[] prefix = "gokz_top_")
{
	StringMap values = new StringMap();
	bool complete;
	if (!ReadTopSettings(TOP_CONFIG_DIR ... "/settings.cfg", values, complete))
		SetFailState("Cannot read GOKZ.TOP settings.cfg");
	char value[1024];
	for (int i; i < sizeof(sTopSettings); i++)
	{
		if (StrContains(sTopSettings[i], prefix) != 0 || !values.GetString(sTopSettings[i], value, sizeof(value))) continue;
		ConVar setting = FindConVar(sTopSettings[i]);
		if (setting != null) setting.SetString(value);
	}
	delete values;
}
