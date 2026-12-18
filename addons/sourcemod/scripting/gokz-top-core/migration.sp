// The files are shared across instances, but each process has its own loaded plugins.
void RetireTopPlugins()
{
	static const char retired[][] = {"board", "ljroom", "reviews", "replays"};
	static const char replacements[][] = {"profile", "maps", "maps", "jumpstats"};
	char folder[PLATFORM_MAX_PATH], archive[PLATFORM_MAX_PATH];
	BuildPath(Path_SM, folder, sizeof(folder), "plugins/disabled");
	for (int i; i < sizeof(retired); i++)
	{
		char file[64], source[PLATFORM_MAX_PATH], target[PLATFORM_MAX_PATH];
		FormatEx(file, sizeof(file), "gokz-top-%s.smx", retired[i]);
		BuildPath(Path_SM, source, sizeof(source), "plugins/%s", file);
		bool loaded = FindPluginByFile(file) != INVALID_HANDLE;
		if (!loaded && !FileExists(source)) continue;
		BuildPath(Path_SM, target, sizeof(target), "plugins/gokz-top-%s.smx", replacements[i]);
		if (!FileExists(target))
		{
			LogError("Keeping %s until gokz-top-%s.smx is installed", file, replacements[i]);
			continue;
		}
		if (FileExists(source))
		{
			if (!archive[0])
			{
				if (!DirExists(folder) && !CreateDirectory(folder, 493) && !DirExists(folder))
				{
					LogError("Cannot create %s", folder);
					return;
				}
				FormatEx(archive, sizeof(archive), "%s/upgrade-%d-%08x", folder, GetTime(), GetURandomInt());
				if (!CreateDirectory(archive, 493))
				{
					LogError("Cannot create %s", archive);
					return;
				}
			}
			FormatEx(target, sizeof(target), "%s/%s", archive, file);
			if (RenameFile(target, source))
				LogMessage("Archived %s in %s", file, archive);
			else if (FileExists(source))
				LogError("Cannot archive %s in %s", file, archive);
		}
		if (loaded) ServerCommand("sm plugins unload %s", file);
	}
}

static bool ImportTopSettings(const char[] folder)
{
	char path[PLATFORM_MAX_PATH];
	FormatEx(path, sizeof(path), "%s/settings.cfg", folder);
	StringMap overrides = new StringMap();
	bool complete;
	bool readable = ReadTopSettings(path, overrides, complete);
	if (!readable || complete)
	{
		delete overrides;
		return readable;
	}

	static const char modules[][] = {"core", "records", "servers", "replays", "board", "profile", "reviews", "ljroom", "jumpstats", "maps"};
	StringMap legacy = new StringMap();
	char source[PLATFORM_MAX_PATH];
	for (int i; i < sizeof(modules); i++)
	{
		FormatEx(source, sizeof(source), "%s/gokz-top-%s.cfg", folder, modules[i]);
		if (!ReadTopSettings(source, legacy, complete))
		{
			delete legacy;
			delete overrides;
			return false;
		}
	}

	// Append only missing assignments. A partial write can be retried because
	// the completion marker is written last and existing values always win.
	File output = OpenFile(path, "a");
	bool ok = output != null && output.WriteLine("\n// GOKZ.TOP settings. Keep the server group key in apikey.cfg.");
	char value[1024];
	int imported;
	for (int i; ok && i < sizeof(sTopSettings); i++)
	{
		if (overrides.ContainsKey(sTopSettings[i]) || !legacy.GetString(sTopSettings[i], value, sizeof(value))) continue;
		ok = output.WriteLine("%s \"%s\"", sTopSettings[i], value);
		if (ok) imported++;
	}
	ok = ok && output.WriteLine(TOP_SETTINGS_MARKER) && output.Flush();
	delete output;
	delete legacy;
	delete overrides;
	if (ok) LogMessage("Imported %d legacy GOKZ.TOP settings", imported);
	return ok;
}

bool MigrateTopSettings(const char[] folder)
{
	if (!DirExists(folder) && !CreateDirectory(folder, 511) && !DirExists(folder)) return false;
	// After migration, a shared or read-only installation needs no writer lock.
	char path[PLATFORM_MAX_PATH];
	FormatEx(path, sizeof(path), "%s/settings.cfg", folder);
	StringMap current = new StringMap();
	bool complete;
	bool readable = ReadTopSettings(path, current, complete);
	delete current;
	if (!readable || complete) return readable;

	char lock[PLATFORM_MAX_PATH];
	FormatEx(lock, sizeof(lock), "%s/.settings-import", folder);
	if (!CreateDirectory(lock, 448)) return false;
	bool ok = ImportTopSettings(folder);
	RemoveDir(lock);
	return ok;
}
