// No network requests or game state. Test both API versions and UTC offset formatting.
#include <sourcemod>
#undef REQUIRE_PLUGIN
#define FormatTime FixtureTime
#include <gokz/top>
#undef FormatTime
#pragma newdecls required
#pragma semicolon 1

int gChecks;

void Check(bool ok, const char[] label)
{
	if (!ok) SetFailState("api-helpers-test: %s", label);
	gChecks++;
}

void CheckURL(const char[] base, const char[] route, const char[] expected)
{
	char url[128];
	Check(GOKZTop_BuildAPIURL(base, route, url, sizeof(url)) && StrEqual(url, expected), expected);
}

void FixtureTime(char[] buffer, int capacity, const char[] pattern, int timestamp)
{
	Check(StrEqual(pattern, "%Y-%m-%dT%H:%M:%S%z"), "local time format");
	strcopy(buffer, capacity, timestamp == 1 ? "2026-03-01T04:05:06+0530" : "2026-03-01T04:05:06-0800");
}

public void OnPluginStart()
{
	CheckURL("https://example.test", "/v1/records", "https://example.test/v1/records");
	CheckURL(" https://example.test/v1/ ", "/v1/records/check", "https://example.test/v1/records/check");
	CheckURL("https://example.test/api/v1", "/v0/maps/name/kz_test", "https://example.test/api/v0/maps/name/kz_test");
	CheckURL("https://example.test/api/v1///", "/v0/record_filters?map_ids=1", "https://example.test/api/v0/record_filters?map_ids=1");
	CheckURL("https://example.test/api/v0", "/v1/maps", "https://example.test/api/v1/maps");
	CheckURL("https://example.test/v10/", "/v1/maps", "https://example.test/v10/v1/maps");
	CheckURL("https://example.test/v1", "/custom", "https://example.test/v1/custom");
	char url[] = "https://x/v1/a";
	Check(GOKZTop_BuildAPIURL("https://x", "/v1/a", url, sizeof(url)) && StrEqual(url, "https://x/v1/a"), "exact fit");
	Check(!GOKZTop_BuildAPIURL("https://x", "/v1/aa", url, sizeof(url)) && !url[0], "no partial routes");
	Check(!GOKZTop_BuildAPIURL(" ", "/v1/a", url, sizeof(url)), "empty base");
	Check(!GOKZTop_BuildAPIURL("https://x", "v1/a", url, sizeof(url)), "relative path");
	char stamp[32];
	GOKZTop_FormatLocalISOTime(stamp, sizeof(stamp), 1);
	Check(StrEqual(stamp, "2026-03-01T04:05:06+05:30"), "positive offset");
	GOKZTop_FormatLocalISOTime(stamp, sizeof(stamp), 2);
	Check(StrEqual(stamp, "2026-03-01T04:05:06-08:00"), "negative offset");
	PrintToServer("[api-helpers-test] PASS assertions=%d", gChecks);
}
