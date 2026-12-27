#if defined _gokz_top_splits_included_
	#endinput
#endif
#define _gokz_top_splits_included_

/**
 * Optional direct-record metadata for the run finishing right now.
 * Call synchronously from GOKZ_OnTimerEnd_Post with the original float time.
 * On success fields begins with a comma and contains JSON object members
 * for appending before the final brace of the serialized record.
 * On failure submit the unchanged base record. Never reuse an earlier value.
 */
#define GOKZTOP_SPLIT_FIELDS_SIZE 4352
native bool GOKZTop_GetRunSplits(int client, int course, int mode, int style, float time, char[] fields, int maxlength);

public SharedPlugin __pl_gokz_top_splits =
{
	name = "gokz-top-splits",
	file = "gokz-top-splits.smx",
#if defined REQUIRE_PLUGIN
	required = 1,
#else
	required = 0,
#endif
};

#if !defined REQUIRE_PLUGIN
public void __pl_gokz_top_splits_SetNTVOptional()
{
	MarkNativeAsOptional("GOKZTop_GetRunSplits");
}
#endif
