bool JobURL(const char[] path, char[] url, int length)
{
	char suffix[512]; strcopy(suffix, sizeof(suffix), path);
	if (EndsWith(gActiveEnvironment, "/v1") || EndsWith(gActiveEnvironment, "/api/v1")) strcopy(suffix, sizeof(suffix), path[3]);
	return Format(url, length, "%s%s", gActiveEnvironment, suffix) < length - 1;
}

bool ReplayDistanceAllowed(float distance)
{
	// Compare the same four-decimal distance that the ranking API sees.
	char units[32];
	return distance > 280.0 && FormatJumpDistance(distance, units, sizeof(units))
		&& !StrEqual(units, "280.0000");
}

bool IsTopTen(JSON_Object body)
{
	if (body == null || body.GetKeyType("eligible") != Type_Bool || !body.GetBool("eligible")
		|| body.GetKeyType("rank") != Type_Int) return false;
	int rank = body.GetInt("rank");
	return rank >= 1 && rank <= 10;
}

void SendClaimedJob()
{
	if (gReporting)
	{
		SendJobRequest(true, "/v1/jumpstats/report");
		return;
	}
	JumpReplayUploadHeader header;
	if (!gActivePath[0] || !ReadJumpReplayUploadHeader(gActivePath, header))
	{
		FinishJob(422);
		return;
	}
	// Also apply the cutoff to outstanding files written by previous versions.
	if (!ReplayDistanceAllowed(header.distance))
	{
		CompleteClaim(false);
		return;
	}
	char endpoint[512];
	Format(endpoint, sizeof(endpoint), "/v1/jumpstats/replay-eligibility?player_steamid64=%s&mode=%s&type=%s&distance=%s&jumped_at_unix=%d", header.steamID64, header.mode, header.jumpType, header.distanceText, header.timestamp);
	SendJobRequest(false, endpoint);
}

void SendJobRequest(bool upload, const char[] endpoint)
{
	if (!FileExists(gClaim))
	{
		gBusy = false;
		return;
	}
	// Never redirect a queued replay or old response to a newly configured API.
	char current[512], key[256]; GOKZTop_GetHTTPConfig(current, sizeof(current), key, sizeof(key));
	TrimString(current);
	int n = strlen(current); if (n && current[n-1] == '/') current[n-1] = '\0';
	if (!key[0] || !StrEqual(current, gActiveEnvironment))
	{
		ReleaseClaim("pending", GetTime() + 5);
		return;
	}
	char url[1024];
	if (!JobURL(endpoint, url, sizeof(url))) { FinishJob(422); return; }
	Handle request = SteamWorks_CreateHTTPRequest(upload ? k_EHTTPMethodPOST : k_EHTTPMethodGET, url);
	if (request == null) { FinishJob(0); return; }
	gActiveRequest = request;
	ApplyCommonHeaders(request, "application/json");
	SteamWorks_SetHTTPRequestHeaderValue(request, "X-Server-Group-Key", key);
	SteamWorks_SetHTTPRequestAbsoluteTimeoutMS(request, gCV_RequestTimeout == null ? 10000 : gCV_RequestTimeout.IntValue * 1000);
	SteamWorks_SetHTTPRequestContextValue(request, upload ? 1 : 0);
	SteamWorks_SetHTTPCallbacks(request, OnJobComplete);
	if (gReporting)
	{
		if (!SteamWorks_SetHTTPRequestRawPostBody(request, "application/json", gReportBody, strlen(gReportBody)))
		{
			CloseJobRequest(request); FinishJob(0); return;
		}
	}
	else if (upload)
	{
		if (!SteamWorks_SetHTTPRequestRawPostBodyFromFile(request, "application/octet-stream", gActivePath))
		{
			CloseJobRequest(request); FinishJob(0); return;
		}
	}
	if (!SteamWorks_SendHTTPRequest(request)) { CloseJobRequest(request); FinishJob(0); }
}

public void OnJobComplete(Handle request, bool failure, bool requestSuccessful, EHTTPStatusCode statusCode, int upload)
{
	if (request != gActiveRequest) return;
	int status = view_as<int>(statusCode);
	if (!IsHTTPResponseOK(failure, requestSuccessful, statusCode))
	{
		CloseJobRequest(request); FinishJob(failure || !requestSuccessful ? 0 : status); return;
	}
	if (upload) { CloseJobRequest(request); FinishJob(201); return; }
	char response[1024];
	bool read = ReadHTTPResponseBody(request, response, sizeof(response)); CloseJobRequest(request);
	JSON_Object body = read ? json_decode(response) : null;
	if (body == null || body.GetKeyType("eligible") != Type_Bool
		|| (body.GetBool("eligible") && body.GetKeyType("rank") != Type_Int))
	{
		if (body != null) { body.Cleanup(); delete body; }
		FinishJob(0); return;
	}
	bool eligible = IsTopTen(body); body.Cleanup(); delete body;
	if (!eligible) { FinishJob(409); return; }

	SendJobRequest(true, "/v1/jumpstats/replay");
}

void FinishJob(int status)
{
	if (status < 200 || status >= 300) LogMessage("[gokz-top-jumpstats] %s=%s attempt=%d status=%d", gReporting ? "report" : "job", gActiveID, gAttempts, status);
	if (status == 401 || status == 403) ReleaseClaim("auth", 0);
	else if (status == 0 || status == 429 || status >= 500)
	{
		int delay = gAttempts == 1 ? 5 : gAttempts == 2 ? 15 : gAttempts == 3 ? 60 : 300;
		if (gAttempts >= 8) ReleaseClaim("exhausted", 0);
		else ReleaseClaim("pending", GetTime() + delay);
	}
	else CompleteClaim(status == 201);
}

void CloseJobRequest(Handle request)
{
	if (gActiveRequest == request) gActiveRequest = null;
	delete request;
}
