-module(asobi_quests_period_tests).

-include_lib("eunit/include/eunit.hrl").

%% 2026-08-04T10:00:00Z, a Tuesday in ISO week 2026-W32.
-define(TUESDAY, 1_785_837_600).
-define(DAY, 86_400).

periods_are_the_three_documented_test() ->
    ?assertEqual([~"none", ~"daily", ~"weekly"], asobi_quests_period:periods()).

none_keys_every_row_the_same_test() ->
    ?assertEqual(~"all", asobi_quests_period:key(~"none", ?TUESDAY)),
    ?assertEqual(~"all", asobi_quests_period:key(~"none", ?TUESDAY + 400 * ?DAY)).

unknown_period_falls_back_to_all_test() ->
    ?assertEqual(~"all", asobi_quests_period:key(~"monthly", ?TUESDAY)).

daily_key_is_the_utc_date_test() ->
    ?assertEqual(~"2026-08-04", asobi_quests_period:key(~"daily", ?TUESDAY)).

daily_key_is_stable_within_the_day_test() ->
    Midnight = ?TUESDAY - 10 * 3600,
    JustBeforeNext = Midnight + ?DAY - 1,
    ?assertEqual(~"2026-08-04", asobi_quests_period:key(~"daily", Midnight)),
    ?assertEqual(~"2026-08-04", asobi_quests_period:key(~"daily", JustBeforeNext)).

daily_key_rolls_at_utc_midnight_test() ->
    Midnight = ?TUESDAY - 10 * 3600,
    ?assertEqual(~"2026-08-03", asobi_quests_period:key(~"daily", Midnight - 1)),
    ?assertEqual(~"2026-08-05", asobi_quests_period:key(~"daily", Midnight + ?DAY)).

weekly_key_is_the_iso_week_test() ->
    ?assertEqual(~"2026-W32", asobi_quests_period:key(~"weekly", ?TUESDAY)).

%% The reason the week is ISO and not "seconds div 604800": a Monday and the
%% Sunday six days later have to agree, and the Sunday before must not.
weekly_key_spans_monday_to_sunday_test() ->
    Monday = ?TUESDAY - ?DAY,
    Sunday = ?TUESDAY + 5 * ?DAY,
    PreviousSunday = ?TUESDAY - 2 * ?DAY,
    ?assertEqual(~"2026-W32", asobi_quests_period:key(~"weekly", Monday)),
    ?assertEqual(~"2026-W32", asobi_quests_period:key(~"weekly", Sunday)),
    ?assertEqual(~"2026-W31", asobi_quests_period:key(~"weekly", PreviousSunday)).

key_1_matches_key_2_at_now_test() ->
    Now = erlang:system_time(second),
    ?assertEqual(asobi_quests_period:key(~"daily", Now), asobi_quests_period:key(~"daily")).

expired_never_includes_the_current_key_test() ->
    Daily = asobi_quests_period:expired_before(~"daily", 0, ?TUESDAY),
    Weekly = asobi_quests_period:expired_before(~"weekly", 0, ?TUESDAY),
    ?assertNot(lists:member(~"2026-08-04", Daily)),
    ?assertNot(lists:member(~"2026-W32", Weekly)).

expired_respects_the_retention_window_test() ->
    Keys = asobi_quests_period:expired_before(~"daily", 30, ?TUESDAY),
    ?assertNot(lists:member(~"2026-07-20", Keys)),
    ?assert(lists:member(~"2026-07-05", Keys)).

expired_is_empty_for_non_recurring_quests_test() ->
    ?assertEqual([], asobi_quests_period:expired_before(~"none", 30, ?TUESDAY)).

%% Why purging names exact keys instead of comparing with `<`: every weekly
%% key sorts above every daily key of the same year, because 'W' is above every
%% digit. A single `period_key < Cutoff` would silently never purge a weekly
%% row, and would purge daily rows from a week that is still live.
weekly_keys_sort_above_every_daily_key_test() ->
    ?assert(~"2026-W01" > ~"2026-12-31"),
    ?assert(~"2026-W32" > ~"2026-08-04").

expired_returns_both_key_spaces_separately_test() ->
    Daily = asobi_quests_period:expired_before(~"daily", 30, ?TUESDAY),
    Weekly = asobi_quests_period:expired_before(~"weekly", 30, ?TUESDAY),
    ?assert(lists:all(fun(K) -> binary:match(K, ~"W") =:= nomatch end, Daily)),
    ?assert(lists:all(fun(K) -> binary:match(K, ~"W") =/= nomatch end, Weekly)).
