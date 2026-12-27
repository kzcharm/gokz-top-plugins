// Isolated menu test. No real clients, menus, API calls or chat messages.
#include <sourcemod>
#include <gokz/core>
#include <gokz/top>

#define GOKZ_TOP_RANK_COUNT 10
char gC_GokzTopRankName[GOKZ_TOP_RANK_COUNT + 1][2];
bool gB_GokzTop = true;

#define GetClientUserId TestUserId
#define GetClientOfUserId TestClient
#define IsValidClient TestValid
#define GOKZTop_IsLeaderboardDataLoaded TestLoaded
#define GOKZTop_IsLeaderboardDataPending TestPending
#define GOKZTop_RefreshLeaderboardData TestRefresh
#define GOKZ_PrintToChat CaptureChat
#include "gokz-top-profile/profile_menu.sp"

int gUserId[] = {0, 101, 102, 103};
bool gPending[4];
bool gAccept;
int gRefreshes;
int gMessages;

int TestUserId(int client) { return gUserId[client]; }
int TestClient(int userId)
{
	for (int client = 1; client < sizeof(gUserId); client++)
	{
		if (gUserId[client] == userId) return client;
	}
	return 0;
}
bool TestValid(int client) { return client > 0 && client < sizeof(gUserId); }
int GetClientDisplayMode(int client) { return client == 2 ? Mode_KZTimer : Mode_Vanilla; }
bool TestLoaded(int client, int mode)
{
	if (GetClientDisplayMode(client) != mode) SetFailState("Wrong profile scope");
	return false;
}
bool TestPending(int client, int mode)
{
	if (GetClientDisplayMode(client) != mode) SetFailState("Wrong pending scope");
	return gPending[client];
}
bool TestRefresh(int client, int mode)
{
	if (GetClientDisplayMode(client) != mode) SetFailState("Wrong refresh scope");
	gRefreshes++;
	gPending[client] = gAccept;
	return gAccept;
}
void CaptureChat(int client, bool prefix, const char[] format, any ...)
{
	if (client != 1 || prefix || !format[0]) SetFailState("Unexpected chat");
	gMessages++;
}
int GetRankForRating(float rating) { return RoundToFloor(rating); }
void SetCachedRank(int client, int mode, int rank)
{
	SetFailState("Unexpected menu for client=%d mode=%d rank=%d", client, mode, rank);
}

public void OnPluginStart()
{
	Profile_OnClientConnected(1);
	ShowProfile(1, 2);
	if (gB_ProfileWaitingForUpdate[1] || gRefreshes != 1) SetFailState("Refused refresh left the menu waiting");
	gAccept = true;
	ShowProfile(1, 2);
	ShowProfile(1, 2);
	if (!gB_ProfileWaitingForUpdate[1] || gRefreshes != 2 || gMessages != 2) SetFailState("Duplicate or missing retry");
	ShowProfile(1, 3);
	if (gRefreshes != 3 || !gPending[3]) SetFailState("Changing player did not start a refresh");
	gPending[3] = false;
	ShowProfile(1, 3);
	if (gRefreshes != 4) SetFailState("Asynchronous failure blocked a retry");
	gPending[3] = false;
	gUserId[3]++;
	Profile_OnLeaderboardDataFetched(3, Mode_Vanilla);
	if (gRefreshes != 4) SetFailState("Reused client slot stole an old request");
	Profile_OnClientDisconnect(1);
	PrintToServer("[profile-requests-test] PASS");
}
