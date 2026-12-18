// Isolated file-only migration regression. Never touch live server cfg.
#include <sourcemod>
#include "../addons/sourcemod/scripting/gokz-top-settings.inc"
#include "../addons/sourcemod/scripting/gokz-top-core/migration.sp"
#pragma newdecls required
#pragma semicolon 1

int assertions;

void Check(bool ok, const char[] label)
{
	if (!ok) SetFailState("settings-migration: %s", label);
	assertions++;
}

void Expect(StringMap values, const char[] key, const char[] expected)
{
	char actual[1024];
	Check(values.GetString(key, actual, sizeof(actual)) && StrEqual(actual, expected), key);
}

public void OnPluginStart()
{
	char folder[PLATFORM_MAX_PATH], path[PLATFORM_MAX_PATH];
	BuildPath(Path_SM, folder, sizeof(folder), "data/top-migration-test-%d-%d", GetTime(), GetRandomInt(1, 99999));
	Check(CreateDirectory(folder, 448), "fixture directory");
	FormatEx(path, sizeof(path), "%s/gokz-top-core.cfg", folder);
	File file = OpenFile(path, "w");
	file.WriteLine("gokz_top_api_base_url \"https://staging-api.gokz.top\" // keep scheme");
	file.WriteLine("gokz_top_api_key \"fixture-secret\"");
	file.WriteLine("gokz_top_request_timeout 13; gokz_top_retry_count 1");
	file.WriteLine("gokz_top_retry_count 4 // last assignment wins");
	file.WriteLine("gokz_top_debug 1");
	file.WriteLine("unrelated_command \"fixture-secret\"");
	delete file;
	FormatEx(path, sizeof(path), "%s/gokz-top-records.cfg", folder);
	file = OpenFile(path, "w");
	file.WriteLine("gokz_top_records_server_id \"\"");
	file.WriteLine("gokz_top_records_replay_timeout 711");
	delete file;
	FormatEx(path, sizeof(path), "%s/gokz-top-servers.cfg", folder);
	file = OpenFile(path, "w");
	file.WriteLine("sm_cvar gokz_top_servers_push_interval 7.5");
	delete file;
	FormatEx(path, sizeof(path), "%s/settings.cfg", folder);
	file = OpenFile(path, "w");
	file.WriteLine("// gokz_top_retry_count 0");
	file.WriteLine("GOKZ_TOP_REQUEST_TIMEOUT \"19\" // explicit override");
	file.WriteLine("gokz_top_debug 0");
	delete file;
	Check(MigrateTopSettings(folder), "first migration");
	int bytes = FileSize(path);
	Check(MigrateTopSettings(folder) && FileSize(path) == bytes, "second migration");
	StringMap settings = new StringMap();
	bool complete;
	Check(ReadTopSettings(path, settings, complete) && complete, "read migrated file");
	Expect(settings, "gokz_top_api_base_url", "https://staging-api.gokz.top");
	Expect(settings, "gokz_top_request_timeout", "19");
	Expect(settings, "gokz_top_retry_count", "4");
	Expect(settings, "gokz_top_debug", "0");
	Expect(settings, "gokz_top_records_server_id", "");
	Expect(settings, "gokz_top_records_replay_timeout", "711");
	Expect(settings, "gokz_top_servers_push_interval", "7.5");
	delete settings;
	file = OpenFile(path, "r");
	char line[1024];
	int count;
	while (file.ReadLine(line, sizeof(line)))
	{
		Check(StrContains(line, "fixture-secret") == -1 && StrContains(line, "gokz_top_api_key") == -1, "secret excluded");
		if (StrContains(line, "gokz_top_request_timeout", false) == 0) count++;
	}
	delete file;
	Check(count == 1, "no duplicate assignment");
	Check(DeleteFile(path), "delete fixture settings");
	Check(MigrateTopSettings(folder), "no existing settings");
	settings = new StringMap();
	complete = false;
	Check(ReadTopSettings(path, settings, complete) && complete, "read new settings");
	Expect(settings, "gokz_top_request_timeout", "13");
	delete settings;
	static const char files[][] = {"settings", "gokz-top-core", "gokz-top-servers", "gokz-top-records"};
	for (int i; i < sizeof(files); i++)
	{
		FormatEx(path, sizeof(path), "%s/%s.cfg", folder, files[i]);
		DeleteFile(path);
	}
	Check(RemoveDir(folder), "cleanup");
	PrintToServer("[settings-migration-test] PASS assertions=%d", assertions);
}
