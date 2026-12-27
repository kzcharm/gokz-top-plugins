void StartSession(int client)
{
	if (gB_SessionActive[client])
	{
		return;
	}

	if (!GetClientAuthId(client, AuthId_SteamID64, gC_PlayerSteamID64[client], sizeof(gC_PlayerSteamID64[]), true))
	{
		return;
	}

	UUID_GenerateV7(gC_SessionID[client], sizeof(gC_SessionID[]));
	GOKZTopPlayers_GetClientIPv4(client, gC_PlayerIP[client], sizeof(gC_PlayerIP[]));
	GOKZTop_FormatLocalISOTime(gC_ConnectedAt[client], sizeof(gC_ConnectedAt[]), GetTime());
	gC_ClientLanguage[client][0] = '\0';

	gB_SessionActive[client] = true;
	gRegistration[client] = Registration_Unsent;

	if (QueryClientConVar(client, "cl_language", OnClientLanguageQueried) == QUERYCOOKIE_FAILED)
	{
		GOKZTopPlayers_GetServerLanguageCode(gC_ClientLanguage[client], sizeof(gC_ClientLanguage[]));
		SendConnectEventOnce(client);
		return;
	}

	CreateTimer(GOKZ_TOP_LANGUAGE_QUERY_FALLBACK, Timer_SendConnectFallback, GetClientUserId(client));
}

void EndSession(int client)
{
	if (gRegistration[client] == Registration_Dispatched || gRegistration[client] == Registration_Confirmed)
	{
		char disconnectAt[GOKZ_TOP_TIMESTAMP_LENGTH];
		GOKZTop_FormatLocalISOTime(disconnectAt, sizeof(disconnectAt), GetTime());

		SendDisconnectEvent(client, disconnectAt);
	}

	ClearSession(client);
}

void ClearSession(int client)
{
	gB_SessionActive[client] = false;
	gRegistration[client] = Registration_Unsent;
	gC_SessionID[client][0] = '\0';
	gC_PlayerSteamID64[client][0] = '\0';
	gC_PlayerIP[client][0] = '\0';
	gC_ConnectedAt[client][0] = '\0';
	gC_ClientLanguage[client][0] = '\0';
}

void RetryPendingSessions()
{
	for (int client = 1; client <= MaxClients; client++)
	{
		if (!gB_SessionActive[client] || !IsClientInGame(client)) continue;
		// An explicit key reload can resume a rejected or exhausted registration.
		if (gRegistration[client] == Registration_Failed) gRegistration[client] = Registration_Unsent;
		SendConnectEventOnce(client);
	}
}

public Action Timer_SendHeartbeats(Handle timer)
{
	for (int client = 1; client <= MaxClients; client++)
	{
		if (!gB_SessionActive[client])
		{
			continue;
		}

		if (!IsClientInGame(client))
		{
			EndSession(client);
			continue;
		}

		if (gRegistration[client] == Registration_Confirmed) SendHeartbeatEvent(client);
		else if (gRegistration[client] == Registration_Unsent) SendConnectEventOnce(client);
	}

	return Plugin_Continue;
}

public void OnClientLanguageQueried(QueryCookie cookie, int client, ConVarQueryResult result, const char[] cvarName, const char[] cvarValue)
{
	if (!gB_SessionActive[client] || gRegistration[client] != Registration_Unsent)
	{
		return;
	}

	if (result == ConVarQuery_Okay)
	{
		GOKZTopPlayers_NormalizeClientLanguage(cvarValue, gC_ClientLanguage[client], sizeof(gC_ClientLanguage[]));
		if (gC_ClientLanguage[client][0] == '\0')
		{
			GOKZTopPlayers_GetServerLanguageCode(gC_ClientLanguage[client], sizeof(gC_ClientLanguage[]));
		}
	}
	else
	{
		GOKZTopPlayers_GetServerLanguageCode(gC_ClientLanguage[client], sizeof(gC_ClientLanguage[]));
	}

	SendConnectEventOnce(client);
}

public Action Timer_SendConnectFallback(Handle timer, any userid)
{
	int client = GetClientOfUserId(userid);
	if (client != 0 && gB_SessionActive[client] && !gC_ClientLanguage[client][0])
	{
		GOKZTopPlayers_GetServerLanguageCode(gC_ClientLanguage[client], sizeof(gC_ClientLanguage[]));
		SendConnectEventOnce(client);
	}

	return Plugin_Stop;
}

void SendConnectEventOnce(int client)
{
	if (!gB_SessionActive[client] || gRegistration[client] != Registration_Unsent
		|| !gC_ClientLanguage[client][0] || !HasAPIKey())
	{
		return;
	}

	char mapName[PLATFORM_MAX_PATH * 2];
	GOKZTopPlayers_EscapeJSONString(gC_MapName, mapName, sizeof(mapName));

	char payload[GOKZ_TOP_SESSION_BODY_LENGTH];
	Format(payload, sizeof(payload),
		"{\"session_id\":\"%s\",\"player_steamid64\":\"%s\",\"connected_at\":\"%s\",\"ip_address\":\"%s\",\"map_name\":\"%s\",\"client_language\":\"%s\"}",
		gC_SessionID[client],
		gC_PlayerSteamID64[client],
		gC_ConnectedAt[client],
		gC_PlayerIP[client],
		mapName,
		gC_ClientLanguage[client]);

	PostSessionEvent("connect", payload);
}

void SendHeartbeatEvent(int client)
{
	char heartbeatAt[GOKZ_TOP_TIMESTAMP_LENGTH];
	GOKZTop_FormatLocalISOTime(heartbeatAt, sizeof(heartbeatAt), GetTime());

	char payload[GOKZ_TOP_SESSION_BODY_LENGTH];
	Format(payload, sizeof(payload),
		"{\"session_id\":\"%s\",\"heartbeat_at\":\"%s\"}",
		gC_SessionID[client],
		heartbeatAt);

	PostSessionEvent("heartbeat", payload);
}

void SendDisconnectEvent(int client, const char[] disconnectAt)
{
	char payload[GOKZ_TOP_SESSION_BODY_LENGTH];
	Format(payload, sizeof(payload),
		"{\"session_id\":\"%s\",\"disconnect_at\":\"%s\"}",
		gC_SessionID[client],
		disconnectAt);

	PostSessionEvent("disconnect", payload);
}
