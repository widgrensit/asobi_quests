-module(asobi_quests_lua_tests).

-include_lib("eunit/include/eunit.hrl").

%% Luerl decodes a Lua table into a proplist keyed by binaries, and every Lua
%% number is a float. Both have to survive the trip into changeset params.
lua_table_becomes_params_test() ->
    Spec = [
        {~"quest_key", ~"daily_kills"},
        {~"title", ~"Ten kills"},
        {~"counter", ~"kills"},
        {~"target", 10.0},
        {~"period", ~"daily"},
        {~"reward_currency", ~"gold"},
        {~"reward_amount", 100.0}
    ],
    ?assertEqual(
        {ok, #{
            quest_key => ~"daily_kills",
            title => ~"Ten kills",
            counter => ~"kills",
            target => 10,
            period => ~"daily",
            reward_currency => ~"gold",
            reward_amount => 100
        }},
        asobi_quests_lua:to_params(Spec)
    ).

erlang_map_is_accepted_unchanged_test() ->
    Spec = #{quest_key => ~"k", title => ~"t", counter => ~"c", target => 3},
    ?assertEqual({ok, Spec}, asobi_quests_lua:to_params(Spec)).

float_target_truncates_test() ->
    {ok, #{target := Target}} = asobi_quests_lua:to_params(#{
        quest_key => ~"k", counter => ~"c", target => 7.0
    }),
    ?assertEqual(7, Target),
    ?assert(is_integer(Target)).

%% A stray key must not reach the changeset. A typo has to stay a typo rather
%% than silently becoming a field nobody set.
unknown_keys_are_dropped_test() ->
    {ok, Params} = asobi_quests_lua:to_params(#{
        quest_key => ~"k", counter => ~"c", target => 1, reward => 5
    }),
    ?assertEqual([counter, quest_key, target], lists:sort(maps:keys(Params))).

array_style_table_is_rejected_test() ->
    ?assertEqual(error, asobi_quests_lua:to_params([{1, ~"a"}, {2, ~"b"}])).

non_table_is_rejected_test() ->
    ?assertEqual(error, asobi_quests_lua:to_params(42)),
    ?assertEqual(
        {error, ~"define requires a table"}, asobi_quests_lua:define(ill_typed(42))
    ).

%% Reached before any database call, so this is a real assertion without a
%% repo: a zero or negative amount is refused rather than written.
non_positive_progress_is_refused_test() ->
    ?assertEqual(
        {error, ~"amount must be a positive number"},
        asobi_quests_lua:progress(~"p", ~"kills", 0)
    ),
    ?assertEqual(
        {error, ~"amount must be a positive number"},
        asobi_quests_lua:progress(~"p", ~"kills", -3.0)
    ).

wrong_argument_types_are_refused_test() ->
    ?assertEqual(
        {error, ~"progress requires (player_id, counter, amount)"},
        asobi_quests_lua:progress(~"p", ill_typed(7), 1)
    ),
    ?assertEqual({error, ~"status requires (player_id)"}, asobi_quests_lua:status(ill_typed(nil))),
    ?assertEqual(
        {error, ~"claim requires (player_id, quest_key)"},
        asobi_quests_lua:claim(~"p", ill_typed(1))
    ).

ill_typed(Term) ->
    asobi_quests_test_typing:ill_typed(Term).
