// LocalDB owns the connection, map IDs and records. Keep one clone per
// connection and reject callbacks from older connections and map loads.
Database gDB;
bool gPg, gMy, gSQLiteBinary;

static int sConnection, sSchemaAttempts;
static bool sReady, sMapPending;
static int sLoad, sMapEpoch, sMapID, sCourseID, sCourseAttempts;

void SplitDB_Close()
{
	++sConnection;
	++sLoad;
	sReady = false;
	sMapPending = false;
	gCourseID = 0;
	gPg = gMy = gSQLiteBinary = false;
	delete gDB;
}

void SplitDB_Connect()
{
	SplitDB_Close();
	gDB = GOKZ_DB_GetDatabase();
	if (gDB == null) return;

	// Stock GOKZ and AXEKZ assign different values to DatabaseType.
	char driver[16];
	gDB.Driver.GetIdentifier(driver, sizeof(driver));
	gPg = StrEqual(driver, "pgsql");
	gMy = StrEqual(driver, "mysql");
	sSchemaAttempts = 0;
	if (gPg || gMy) SplitDB_Migrate();
	else if (StrEqual(driver, "sqlite"))
	{
		// SQLite builds before 3.45 and builds without JSON need plain text.
		gDB.Query(SplitDB_ProbeJSON, "SELECT typeof(jsonb('[]'))", sConnection);
	}
	else
	{
		LogError("Unsupported LocalDB driver %s", driver);
		SplitDB_Close();
	}
}

public void SplitDB_ProbeJSON(Database db, DBResultSet rows, const char[] error, int connection)
{
	if (connection != sConnection) return;
	char storage[16];
	if (rows != null && rows.FetchRow()) rows.FetchString(0, storage, sizeof(storage));
	gSQLiteBinary = StrEqual(storage, "blob");
	SplitDB_Migrate();
}

static void SplitDB_Migrate()
{
	++sSchemaAttempts;
	if (gPg)
	{
		Transaction txn = new Transaction();
		txn.AddQuery("SET LOCAL lock_timeout='3s'");
		txn.AddQuery("SELECT pg_advisory_xact_lock(753610413)");
		txn.AddQuery("CREATE TABLE IF NOT EXISTS gokz.course_split (\
			id UUID PRIMARY KEY, map_course_id INTEGER NOT NULL REFERENCES gokz.map_course(id) ON DELETE CASCADE,\
			mode SMALLINT NOT NULL DEFAULT -1, bsp_sha256 CHAR(64) NOT NULL, revision INTEGER NOT NULL CHECK (revision > 0),\
			timing_version INTEGER NOT NULL CHECK (timing_version > 0), is_enabled BOOLEAN NOT NULL DEFAULT TRUE, definition JSONB NOT NULL,\
			created_at TIMESTAMPTZ(0) NOT NULL DEFAULT NOW(), UNIQUE(map_course_id,bsp_sha256,mode,revision))");
		txn.AddQuery("ALTER TABLE gokz.record ADD COLUMN IF NOT EXISTS course_split_id UUID REFERENCES gokz.course_split(id) ON DELETE SET NULL,\
			ADD COLUMN IF NOT EXISTS split_times JSONB");
		txn.AddQuery("CREATE INDEX IF NOT EXISTS record_course_split ON gokz.record(course_split_id)");
		txn.AddQuery("CREATE INDEX IF NOT EXISTS record_split_pb ON gokz.record(steamid64,map_course_id,mode,style,run_time_ms,id)");
		gDB.Execute(txn, SplitDB_Ready, SplitDB_MigrationFailed, sConnection);
		return;
	}

	// Neither SQLite nor MySQL supports ADD COLUMN IF NOT EXISTS across
	// all supported versions. Probe before the additive upgrade.
	if (gMy)
	{
		gDB.Query(SplitDB_Inspect, "SELECT COLUMN_NAME FROM information_schema.COLUMNS WHERE TABLE_SCHEMA=DATABASE() AND LOWER(TABLE_NAME)='times' \
			UNION SELECT INDEX_NAME FROM information_schema.STATISTICS WHERE TABLE_SCHEMA=DATABASE() AND LOWER(TABLE_NAME)='times' \
			UNION SELECT 'split_fk' FROM information_schema.KEY_COLUMN_USAGE WHERE TABLE_SCHEMA=DATABASE() AND LOWER(TABLE_NAME)='times' \
			AND COLUMN_NAME='course_split_id' AND REFERENCED_TABLE_NAME='course_split'", sConnection);
	}
	else gDB.Query(SplitDB_Inspect, "PRAGMA table_info(Times)", sConnection);
}

public void SplitDB_Inspect(Database db, DBResultSet rows, const char[] error, int connection)
{
	if (connection != sConnection) return;
	if (rows == null || !rows.RowCount)
	{
		SplitDB_RetryMigration("Times metadata unavailable", error);
		return;
	}
	bool id, times, fk, lookup, pb;
	char name[128];
	while (rows.FetchRow())
	{
		rows.FetchString(gMy ? 0 : 1, name, sizeof(name));
		if (StrEqual(name, "course_split_id", false)) id = true;
		else if (StrEqual(name, "split_times", false)) times = true;
		else if (StrEqual(name, "split_fk")) fk = true;
		else if (StrEqual(name, "record_course_split")) lookup = true;
		else if (StrEqual(name, "record_split_pb")) pb = true;
	}

	Transaction txn = new Transaction();
	char query[1536];
	if (gMy)
	{
		txn.AddQuery("CREATE TABLE IF NOT EXISTS course_split (\
			id CHAR(36) CHARACTER SET ascii PRIMARY KEY, map_course_id INT UNSIGNED NOT NULL,\
			mode SMALLINT NOT NULL DEFAULT -1, bsp_sha256 CHAR(64) CHARACTER SET ascii NOT NULL, revision INT NOT NULL CHECK (revision > 0),\
			timing_version INT NOT NULL CHECK (timing_version > 0), is_enabled BOOLEAN NOT NULL DEFAULT TRUE, definition JSON NOT NULL,\
			created_at TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP, UNIQUE(map_course_id,bsp_sha256,mode,revision),\
			FOREIGN KEY(map_course_id) REFERENCES MapCourses(MapCourseID) ON DELETE CASCADE) ENGINE=InnoDB");
		// MySQL DDL commits implicitly. Keep the Times upgrade in one ALTER.
		strcopy(query, sizeof(query), "ALTER TABLE Times ");
		if (!id) StrCat(query, sizeof(query), "ADD COLUMN course_split_id CHAR(36) CHARACTER SET ascii NULL,");
		if (!times) StrCat(query, sizeof(query), "ADD COLUMN split_times JSON NULL,");
		if (!lookup) StrCat(query, sizeof(query), "ADD INDEX record_course_split(course_split_id),");
		if (!fk) StrCat(query, sizeof(query), "ADD FOREIGN KEY(course_split_id) REFERENCES course_split(id) ON DELETE SET NULL,");
		if (!pb) StrCat(query, sizeof(query), "ADD INDEX record_split_pb(SteamID32,MapCourseID,Mode,Style,RunTime,TimeID),");
		int last = strlen(query) - 1;
		if (query[last] == ',')
		{
			query[last] = '\0';
			txn.AddQuery(query);
		}
	}
	else
	{
		FormatEx(query, sizeof(query), "CREATE TABLE IF NOT EXISTS course_split (\
			id TEXT PRIMARY KEY NOT NULL, map_course_id INTEGER NOT NULL REFERENCES MapCourses(MapCourseID) ON DELETE CASCADE,\
			mode SMALLINT NOT NULL DEFAULT -1, bsp_sha256 CHAR(64) NOT NULL, revision INTEGER NOT NULL CHECK (revision > 0),\
			timing_version INTEGER NOT NULL CHECK (timing_version > 0), is_enabled INTEGER NOT NULL DEFAULT 1, definition %s NOT NULL,\
			created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP, UNIQUE(map_course_id,bsp_sha256,mode,revision))",
			gSQLiteBinary ? "BLOB" : "TEXT");
		txn.AddQuery(query);
		if (!id) txn.AddQuery("ALTER TABLE Times ADD COLUMN course_split_id TEXT REFERENCES course_split(id) ON DELETE SET NULL");
		if (!times) txn.AddQuery(gSQLiteBinary ? "ALTER TABLE Times ADD COLUMN split_times BLOB" : "ALTER TABLE Times ADD COLUMN split_times TEXT");
		txn.AddQuery("CREATE INDEX IF NOT EXISTS record_course_split ON Times(course_split_id)");
		txn.AddQuery("CREATE INDEX IF NOT EXISTS record_split_pb ON Times(SteamID32,MapCourseID,Mode,Style,RunTime,TimeID)");
	}
	gDB.Execute(txn, SplitDB_Ready, SplitDB_MigrationFailed, connection);
}

public void SplitDB_MigrationFailed(Database db, int connection, int count, const char[] error, int failed, any[] data)
{
	if (connection == sConnection) SplitDB_RetryMigration("Split schema migration failed", error);
}

static void SplitDB_RetryMigration(const char[] message, const char[] error)
{
	// Stock LocalDB announces its connection before its table transaction
	// completes. Other instances may also have just applied the same ALTER.
	if (sSchemaAttempts < 4) CreateTimer(1.0, SplitDB_Retry, sConnection);
	else LogError("%s (%s)", message, error);
}

public Action SplitDB_Retry(Handle timer, int connection)
{
	if (connection == sConnection && !sReady) SplitDB_Migrate();
	return Plugin_Stop;
}

public void SplitDB_Ready(Database db, int connection, int count, DBResultSet[] rows, any[] data)
{
	if (connection != sConnection) return;
	sReady = true;
	if (sMapPending && sMapEpoch == gMapEpoch) SplitDB_Map();
}

void SplitDB_Map()
{
	++sLoad;
	sMapEpoch = gMapEpoch;
	sMapPending = !sReady;
	gCourseID = 0;
	if (gSiteWaiting || !sReady || !GOKZ_DB_IsMapSetUp()) return;
	sMapID = GOKZ_DB_GetCurrentMapID();
	if (sMapID <= 0 || !SplitDB_Hex(gBspHash, 64)) return;
	sCourseAttempts = 0;
	SplitDB_Lookup();
}

bool SplitDB_Hex(const char[] text, int length)
{
	if (strlen(text) != length) return false;
	for (int i = 0; i < length; i++)
	{
		if (!IsCharNumeric(text[i]) && !(text[i] >= 'a' && text[i] <= 'f') && !(text[i] >= 'A' && text[i] <= 'F')) return false;
	}
	return true;
}

static bool SplitDB_Current(int request)
{
	return request == sLoad && sMapEpoch == gMapEpoch && sReady
		&& GOKZ_DB_IsMapSetUp() && GOKZ_DB_GetCurrentMapID() == sMapID;
}

static void SplitDB_Lookup()
{
	++sCourseAttempts;
	char query[512];
	FormatEx(query, sizeof(query), "SELECT %s,(SELECT MAX(revision) FROM %s WHERE map_course_id=%s AND bsp_sha256='%s' AND mode=%d),m.name \
		FROM %s WHERE %s=%d AND %s=0",
		gPg ? "c.id" : "c.MapCourseID", gPg ? "gokz.course_split" : "course_split", gPg ? "c.id" : "c.MapCourseID",
		gBspHash, gSeedMode, gPg ? "gokz.map_course c JOIN gokz.map m ON m.id=c.map_id" : "MapCourses c JOIN Maps m ON m.MapID=c.MapID",
		gPg ? "c.map_id" : "c.MapID", sMapID, gPg ? "c.course" : "c.Course");
	gDB.Query(SplitDB_Course, query, sLoad);
}

public Action SplitDB_RetryCourse(Handle timer, int request)
{
	if (SplitDB_Current(request)) SplitDB_Lookup();
	return Plugin_Stop;
}

public void SplitDB_Course(Database db, DBResultSet rows, const char[] error, int request)
{
	if (!SplitDB_Current(request)) return;
	if (rows == null)
	{
		LogError("Could not resolve the main course (%s)", error);
		return;
	}
	if (!rows.FetchRow())
	{
		// The course registration query can follow the map setup forward.
		if (sCourseAttempts < 8) CreateTimer(1.0, SplitDB_RetryCourse, request, TIMER_FLAG_NO_MAPCHANGE);
		else LogError("No main course row for map %d", sMapID);
		return;
	}
	// A delayed stock map-setup callback can itself be stale. Never bind a
	// new BSP hash to the previous map's course, even if its ID is current.
	char stored[PLATFORM_MAX_PATH], current[PLATFORM_MAX_PATH];
	rows.FetchString(2, stored, sizeof(stored));
	GetCurrentMapDisplayName(current, sizeof(current));
	if (!StrEqual(stored, current, false)) return;
	sCourseID = rows.FetchInt(0);
	Transaction txn = new Transaction();
	int count;
	for (int slot = 0; slot <= MODE_COUNT; slot++)
	{
		if (!gPublished[slot].id[0]) continue;
		if (SplitDB_Add(txn, gPublished[slot].id, slot - 1, gPublished[slot].revision,
			gPublished[slot].timing, gPublished[slot].enabled, gPublished[slot].definition)) count++;
	}
	// A local seed bootstraps offline maps. Do not let a draft supersede
	// a published definition or tombstone for the same mode.
	if (gSeedJson[0] && !gPublished[gSeedMode + 1].id[0] && (rows.IsFieldNull(1) || rows.FetchInt(1) < gSeedRevision)
		&& SplitDB_Add(txn, gSeedId, gSeedMode, gSeedRevision, gSeedTiming, gSeedEnabled, gSeedJson)) count++;
	if (!count)
	{
		delete txn;
		SplitDB_Select();
		return;
	}
	gDB.Execute(txn, SplitDB_Inserted, SplitDB_ImportFailed, request);
}

// Keep immutable revisions when two instances sync the same course.
static bool SplitDB_Add(Transaction txn, const char[] id, int mode, int revision, int timing, bool enabled, const char[] definition)
{
	static char escaped[131073], query[132096];
	if (!Split_UUID(id) || !gDB.Escape(definition, escaped, sizeof(escaped)))
	{
		LogError("Invalid split definition for map %d", sMapID);
		return false;
	}
	FormatEx(query, sizeof(query), "%s INTO %s (id,map_course_id,mode,bsp_sha256,revision,timing_version,is_enabled,definition) \
		VALUES ('%s',%d,%d,'%s',%d,%d,%s,%s'%s'%s) %s",
		gPg || gMy ? "INSERT" : "INSERT OR IGNORE", gPg ? "gokz.course_split" : "course_split", id, sCourseID,
		mode, gBspHash, revision, timing, gPg ? (enabled ? "TRUE" : "FALSE") : (enabled ? "1" : "0"),
		gSQLiteBinary ? "jsonb(" : "", escaped, gSQLiteBinary ? ")" : "",
		gPg ? "ON CONFLICT DO NOTHING" : gMy ? "ON DUPLICATE KEY UPDATE id=id" : "");
	txn.AddQuery(query);
	return true;
}

public void SplitDB_Inserted(Database db, int request, int count, DBResultSet[] rows, any[] data)
{
	if (SplitDB_Current(request)) SplitDB_Select();
}

public void SplitDB_ImportFailed(Database db, int request, int count, const char[] error, int failed, any[] data)
{
	if (!SplitDB_Current(request)) return;
	LogError("Split import failed for map %d (%s)", sMapID, error);
	SplitDB_Select();
}

static void SplitDB_Select()
{
	// Apply the enabled flag after choosing the highest revision for each
	// mode. A disabled revision must not reveal an older enabled revision.
	char query[1024];
	FormatEx(query, sizeof(query), "SELECT s.mode,s.id,s.timing_version,CASE WHEN s.is_enabled THEN 1 ELSE 0 END,%s,s.revision \
		FROM %s s WHERE s.map_course_id=%d AND s.bsp_sha256='%s' AND NOT EXISTS (SELECT 1 FROM %s newer \
		WHERE newer.map_course_id=s.map_course_id AND newer.bsp_sha256=s.bsp_sha256 AND newer.mode=s.mode AND newer.revision>s.revision) \
		ORDER BY s.mode",
		gSQLiteBinary ? "json(s.definition)" : "s.definition", gPg ? "gokz.course_split" : "course_split",
		sCourseID, gBspHash, gPg ? "gokz.course_split" : "course_split");
	gDB.Query(SplitDB_Layouts, query, sLoad);
}

public void SplitDB_Layouts(Database db, DBResultSet rows, const char[] error, int request)
{
	if (!SplitDB_Current(request)) return;
	if (rows == null)
	{
		LogError("Split layout query failed for map %d (%s)", sMapID, error);
		return;
	}
	static char definition[65537];
	char id[37];
	// A missing mode override (for example after an insert collision)
	// must not silently expose the shared layout.
	for (int i = 0; i <= MODE_COUNT; i++)
		if (gPublished[i].id[0]) Split_LayoutReady(i - 1, gPublished[i].id, gPublished[i].timing, false, "");
	while (rows.FetchRow())
	{
		int mode = rows.FetchInt(0);
		if (mode < -1 || mode >= MODE_COUNT) continue;
		rows.FetchString(1, id, sizeof(id));
		int timing = rows.FetchInt(2);
		bool enabled = rows.FetchInt(3) != 0;
		int slot = mode + 1;
		if (gPublished[slot].id[0] && rows.FetchInt(5) <= gPublished[slot].revision)
		{
			// A colliding revision must not attach new geometry to an old ID.
			if (!StrEqual(id, gPublished[slot].id, false) || timing != gPublished[slot].timing)
			{
				LogError("Split revision conflict on map %d mode %d, refusing incompatible layout", sMapID, mode);
				enabled = false;
			}
			if (!gPublished[slot].enabled) enabled = false;
		}
		else if (gSeedJson[0] && mode == gSeedMode && rows.FetchInt(5) == gSeedRevision && !StrEqual(gSeedId, id, false))
			LogError("Split revision %d on map %d mode %d differs from seed %s, using stored %s", gSeedRevision, sMapID, mode, gSeedId, id);
		if (rows.FetchString(4, definition, sizeof(definition)) >= sizeof(definition) - 1)
		{
			LogError("Split layout %s exceeds 65535 bytes", id);
			enabled = false;
			definition[0] = '\0';
		}
		Split_LayoutReady(mode, id, timing, enabled, definition);
	}
	gCourseID = sCourseID;
	Split_Loaded();
}
