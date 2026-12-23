-module(asobi_quests_SUITE).

-include_lib("common_test/include/ct.hrl").
-include_lib("stdlib/include/assert.hrl").

-export([all/0, init_per_suite/1, end_per_suite/1, init_per_testcase/2, end_per_testcase/2]).
-export([
    migration_apps_includes_this_extension/1,
    migrations_created_the_tables/1,
    readiness_is_core_owned/1,
    define_is_idempotent/1,
    define_rejects_reward_without_currency/1,
    define_rejects_a_bad_period/1,
    progress_advances_and_completes_once/1,
    progress_is_atomic_under_concurrency/1,
    progress_ignores_an_unwatched_counter/1,
    progress_snapshots_the_target/1,
    claim_grants_the_reward_once/1,
    claim_refuses_an_incomplete_quest/1,
    claim_refuses_an_unknown_quest/1,
    status_reports_the_current_period_only/1,
    purge_expired_removes_closed_windows/1,
    deleting_a_player_cascades/1,
    cache_serves_definitions_and_reloads/1,
    lua_surface_round_trip/1,
    rpc_list_and_claim/1
]).

all() ->
    [
        %% First, deliberately: it asserts the not-ready state and then marks
        %% the node ready for every case after it.
        readiness_is_core_owned,
        migration_apps_includes_this_extension,
        migrations_created_the_tables,
        define_is_idempotent,
        define_rejects_reward_without_currency,
        define_rejects_a_bad_period,
        progress_advances_and_completes_once,
        progress_is_atomic_under_concurrency,
        progress_ignores_an_unwatched_counter,
        progress_snapshots_the_target,
        claim_grants_the_reward_once,
        claim_refuses_an_incomplete_quest,
        claim_refuses_an_unknown_quest,
        status_reports_the_current_period_only,
        purge_expired_removes_closed_windows,
        deleting_a_player_cascades,
        cache_serves_definitions_and_reloads,
        lua_surface_round_trip,
        rpc_list_and_claim
    ].

init_per_suite(Config) ->
    {ok, _} = application:ensure_all_started(telemetry),
    {ok, _} = application:ensure_all_started(kura_postgres),
    ok = load(asobi),
    ok = load(asobi_quests),
    {ok, Applied} = kura_migrator:migrate(asobi_repo),
    [{applied, Applied} | Config].

end_per_suite(Config) ->
    _ = stop_cache(),
    Config.

init_per_testcase(_Case, Config) ->
    _ = asobi_repo:delete_all(kura_query:from(asobi_quest_progress)),
    _ = asobi_repo:delete_all(kura_query:from(asobi_quest)),
    Config.

%% A cache left running would serve the next case rows this one deleted.
end_per_testcase(_Case, Config) ->
    _ = stop_cache(),
    Config.

%%====================================================================
%% Migrations
%%====================================================================

%% The point of the whole exercise: kura 2.20 asks the repo which extra
%% applications ship migrations, and asobi answers with the resolved
%% extension set. If this list is missing asobi_quests, its tables are
%% created by nothing.
migration_apps_includes_this_extension(_Config) ->
    {ok, Apps} = kura_migrator:migration_apps(asobi_repo),
    ?assert(lists:member(asobi, Apps)),
    ?assert(lists:member(asobi_quests, Apps)),
    %% Dependency order: core's migrations run before an extension's, because
    %% quest_progress foreign-keys into players.
    ?assert(index_of(asobi, Apps) < index_of(asobi_quests, Apps)).

migrations_created_the_tables(_Config) ->
    ?assertEqual(true, table_exists(~"quests")),
    ?assertEqual(true, table_exists(~"quest_progress")),
    ?assertEqual([~"player_id", ~"quest_id"], cascading_columns(~"quest_progress")).

%%====================================================================
%% Readiness
%%====================================================================

%% The handlers used to carry this check themselves, because nothing else did.
%% Core guards every dispatch now, so what is left for this extension to assert
%% is that the guard it depends on really is closed until migrations finish.
readiness_is_core_owned(_Config) ->
    ?assertNot(asobi_readiness:ready()),
    ?assertMatch({error, #{error := #{code := ~"not_ready"}}}, asobi_readiness:guard()),
    ok = asobi_readiness:mark_ready(),
    ?assert(asobi_readiness:ready()),
    ?assertEqual(ok, asobi_readiness:guard()).

%%====================================================================
%% Definitions
%%====================================================================

define_is_idempotent(_Config) ->
    {ok, _} = asobi_quests:define(spec(~"daily_kills", ~"kills", 10)),
    {ok, _} = asobi_quests:define((spec(~"daily_kills", ~"kills", 10))#{title => ~"Renamed"}),
    {ok, All} = asobi_repo:all(kura_query:from(asobi_quest)),
    ?assertEqual(1, length(All)),
    {ok, #{title := Title}} = asobi_quests:fetch(~"daily_kills"),
    ?assertEqual(~"Renamed", Title).

define_rejects_reward_without_currency(_Config) ->
    Spec = maps:remove(reward_currency, (spec(~"paid", ~"kills", 1))#{reward_amount => 50}),
    ?assertMatch({error, _}, asobi_quests:define(Spec)),
    ?assertEqual({error, not_found}, asobi_quests:fetch(~"paid")).

define_rejects_a_bad_period(_Config) ->
    Spec = (spec(~"monthly", ~"kills", 1))#{period => ~"monthly"},
    ?assertMatch({error, _}, asobi_quests:define(Spec)).

%%====================================================================
%% Progress
%%====================================================================

progress_advances_and_completes_once(Config) ->
    PlayerId = player(Config),
    {ok, _} = asobi_quests:define(spec(~"three", ~"kills", 3)),
    {ok, [First]} = asobi_quests:progress(PlayerId, ~"kills", 1),
    ?assertMatch(#{counter := 1, completed := false, newly_completed := false}, First),
    {ok, [_]} = asobi_quests:progress(PlayerId, ~"kills", 1),
    {ok, [Third]} = asobi_quests:progress(PlayerId, ~"kills", 1),
    ?assertMatch(#{counter := 3, completed := true, newly_completed := true}, Third),
    %% Completion is stamped once. A fourth kill keeps counting and does not
    %% announce a second completion, which is what a client listens on.
    {ok, [Fourth]} = asobi_quests:progress(PlayerId, ~"kills", 1),
    ?assertMatch(#{counter := 4, completed := true, newly_completed := false}, Fourth).

%% The counter primitive quests exists to provide. Read-modify-write here
%% would lose increments; the single ON CONFLICT statement cannot.
progress_is_atomic_under_concurrency(Config) ->
    PlayerId = player(Config),
    {ok, _} = asobi_quests:define(spec(~"race", ~"kills", 1000)),
    Parent = self(),
    Workers = 50,
    _ = [
        spawn_link(fun() ->
            Parent ! {done, asobi_quests:progress(PlayerId, ~"kills", 1)}
        end)
     || _ <- lists:seq(1, Workers)
    ],
    Results = [
        receive
            {done, R} -> R
        after 10_000 -> timeout
        end
     || _ <- lists:seq(1, Workers)
    ],
    ?assertEqual([], [R || R <- Results, not is_ok(R)]),
    ?assertEqual(Workers, counter_of(PlayerId, ~"race")).

progress_ignores_an_unwatched_counter(Config) ->
    PlayerId = player(Config),
    {ok, _} = asobi_quests:define(spec(~"three", ~"kills", 3)),
    ?assertEqual({ok, []}, asobi_quests:progress(PlayerId, ~"deaths", 1)).

%% Retuning a live quest must not un-complete the players who already
%% finished it: that would let them claim a second reward.
progress_snapshots_the_target(Config) ->
    PlayerId = player(Config),
    {ok, _} = asobi_quests:define(spec(~"tuned", ~"kills", 2)),
    {ok, [_]} = asobi_quests:progress(PlayerId, ~"kills", 2),
    {ok, _} = asobi_quests:define((spec(~"tuned", ~"kills", 20))),
    ok = asobi_quests_cache:invalidate(),
    {ok, [After]} = asobi_quests:progress(PlayerId, ~"kills", 1),
    ?assertMatch(#{target := 2, completed := true}, After).

%%====================================================================
%% Claiming
%%====================================================================

claim_grants_the_reward_once(Config) ->
    PlayerId = player(Config),
    {ok, _} = asobi_quests:define(spec(~"reward", ~"kills", 1)),
    {ok, [_]} = asobi_quests:progress(PlayerId, ~"kills", 1),
    Before = balance(PlayerId),
    ?assertEqual(
        {ok, #{quest_key => ~"reward", currency => ~"gold", amount => 100}},
        asobi_quests:claim(PlayerId, ~"reward")
    ),
    ?assertEqual(Before + 100, balance(PlayerId)),
    ?assertEqual({error, already_claimed}, asobi_quests:claim(PlayerId, ~"reward")),
    ?assertEqual(Before + 100, balance(PlayerId)).

claim_refuses_an_incomplete_quest(Config) ->
    PlayerId = player(Config),
    {ok, _} = asobi_quests:define(spec(~"reward", ~"kills", 5)),
    {ok, [_]} = asobi_quests:progress(PlayerId, ~"kills", 1),
    Before = balance(PlayerId),
    ?assertEqual({error, not_completed}, asobi_quests:claim(PlayerId, ~"reward")),
    ?assertEqual(Before, balance(PlayerId)).

claim_refuses_an_unknown_quest(Config) ->
    ?assertEqual({error, quest_not_found}, asobi_quests:claim(player(Config), ~"nope")).

%%====================================================================
%% Status and periods
%%====================================================================

status_reports_the_current_period_only(Config) ->
    PlayerId = player(Config),
    {ok, _} = asobi_quests:define((spec(~"daily", ~"kills", 5))#{period => ~"daily"}),
    {ok, [_]} = asobi_quests:progress(PlayerId, ~"kills", 2),
    {ok, [State]} = asobi_quests:status(PlayerId),
    ?assertMatch(#{quest_key := ~"daily", counter := 2, target := 5, completed := false}, State),
    ?assertEqual(asobi_quests_period:key(~"daily"), maps:get(period_key, State)),

    %% A row from a window that has closed is invisible to today's status.
    ok = insert_progress(PlayerId, ~"daily", ~"1999-01-01", 99),
    {ok, [Again]} = asobi_quests:status(PlayerId),
    ?assertEqual(2, maps:get(counter, Again)).

purge_expired_removes_closed_windows(Config) ->
    PlayerId = player(Config),
    {ok, _} = asobi_quests:define((spec(~"daily", ~"kills", 5))#{period => ~"daily"}),
    {ok, [_]} = asobi_quests:progress(PlayerId, ~"kills", 1),
    Old = asobi_quests_period:key(~"daily", erlang:system_time(second) - 90 * 86_400),
    ok = insert_progress(PlayerId, ~"daily", Old, 3),
    ?assertEqual(2, progress_rows(PlayerId)),
    {ok, Deleted} = asobi_quests:purge_expired(30),
    ?assertEqual(1, Deleted),
    ?assertEqual(1, progress_rows(PlayerId)),
    ?assertEqual(1, counter_of(PlayerId, ~"daily")).

%% The guide's hard rule: an extension FK into players.id must cascade, or the
%% first progress row makes that player undeletable and asobi's guest reaper
%% quietly stops reaping.
deleting_a_player_cascades(_Config) ->
    PlayerId = create_player(),
    {ok, _} = asobi_quests:define(spec(~"cascade", ~"kills", 5)),
    {ok, [_]} = asobi_quests:progress(PlayerId, ~"kills", 1),
    ?assertEqual(1, progress_rows(PlayerId)),
    {ok, Player} = asobi_repo:get(asobi_player, PlayerId),
    {ok, _} = asobi_repo:delete(asobi_player, Player),
    ?assertEqual(0, progress_rows(PlayerId)).

%%====================================================================
%% Cache, Lua, RPC
%%====================================================================

cache_serves_definitions_and_reloads(_Config) ->
    ?assertNot(asobi_quests_cache:loaded()),
    %% Falls back to the database when its process is not running - which is
    %% the state whenever the extension is not supervised, including here.
    {ok, _} = asobi_quests:define(spec(~"cached", ~"kills", 5)),
    ?assertMatch({ok, [#{quest_key := ~"cached"}]}, asobi_quests:active_for(~"kills")),

    {ok, Pid} = asobi_quests_cache:start_link(),
    true = unlink(Pid),
    %% start_link returns after init/1 and before handle_continue, so the table
    %% exists before it holds anything. loaded/0 is the honest question.
    ok = wait_for(fun() -> asobi_quests_cache:loaded() end),
    ?assertMatch({ok, [#{quest_key := ~"cached"}]}, asobi_quests:active_for(~"kills")),

    %% Written behind the cache's back. A stale read here is what proves the
    %% previous assertion came from ETS rather than from the database.
    ok = insert_quest(spec(~"unseen", ~"kills", 5)),
    ?assertEqual(1, active_count(~"kills")),

    ok = asobi_quests_cache:invalidate(),
    ok = wait_for(fun() -> active_count(~"kills") =:= 2 end),

    ok = asobi_quests:deactivate(~"unseen"),
    ok = wait_for(fun() -> active_count(~"kills") =:= 1 end),
    %% Deactivated is not deleted: a claim on one still has to find it.
    ?assertMatch({ok, #{active := false}}, asobi_quests:fetch(~"unseen")).

lua_surface_round_trip(Config) ->
    PlayerId = player(Config),
    %% Exactly what Luerl hands an extension: a proplist of binaries, and
    %% every number a float.
    Spec = [
        {~"quest_key", ~"lua_kills"},
        {~"title", ~"Kills"},
        {~"counter", ~"kills"},
        {~"target", 2.0},
        {~"reward_currency", ~"gold"},
        {~"reward_amount", 25.0}
    ],
    ?assertEqual({ok, #{~"quest_key" => ~"lua_kills"}}, asobi_quests_lua:define(Spec)),
    {ok, [Advance]} = asobi_quests_lua:progress(PlayerId, ~"kills", 2.0),
    ?assertMatch(#{~"newly_completed" := true, ~"target" := 2}, Advance),
    {ok, [State]} = asobi_quests_lua:status(PlayerId),
    ?assertMatch(#{~"quest_key" := ~"lua_kills", ~"completed" := true}, State),
    ?assertMatch({ok, #{~"amount" := 25}}, asobi_quests_lua:claim(PlayerId, ~"lua_kills")),
    ?assertEqual({error, ~"already_claimed"}, asobi_quests_lua:claim(PlayerId, ~"lua_kills")).

rpc_list_and_claim(Config) ->
    PlayerId = player(Config),
    Ctx = #{
        player_id => PlayerId,
        session => self(),
        method => ~"quests.claim",
        transport => ws,
        wire => ~"json"
    },
    {ok, _} = asobi_quests:define(spec(~"rpc", ~"kills", 1)),
    ?assertMatch(
        {ok, #{~"quests" := [#{~"quest_key" := ~"rpc"}]}}, asobi_quests_rpc:list(#{}, Ctx)
    ),
    ?assertEqual(
        {error, ~"quests.not_completed", #{~"quest_key" => ~"rpc"}},
        asobi_quests_rpc:claim(#{~"quest_key" => ~"rpc"}, Ctx)
    ),
    {ok, [_]} = asobi_quests:progress(PlayerId, ~"kills", 1),
    ?assertMatch({ok, #{~"amount" := 100}}, asobi_quests_rpc:claim(#{~"quest_key" => ~"rpc"}, Ctx)),
    ?assertEqual(
        {error, ~"quests.already_claimed", #{~"quest_key" => ~"rpc"}},
        asobi_quests_rpc:claim(#{~"quest_key" => ~"rpc"}, Ctx)
    ),
    %% A handler never reads a player id out of params.
    ?assertEqual(
        {error, ~"quests.invalid_params", #{~"field" => ~"quest_key"}},
        asobi_quests_rpc:claim(#{~"quest_key" => ~"rpc"}, asobi_quests_test_typing:ill_typed(#{}))
    ),
    ?assertEqual(
        {error, ~"quests.not_found", #{~"quest_key" => ~"missing"}},
        asobi_quests_rpc:claim(#{~"quest_key" => ~"missing"}, Ctx)
    ),
    %% Gap 8: define is an operator action now, reached through the ops plane
    %% rather than exported here for a host to route itself.
    ?assertEqual(
        {ok, #{~"quest_key" => ~"via_ops"}},
        asobi_quests_ops:define(spec_map(~"via_ops"), ops_ctx())
    ).

spec_map(Key) ->
    #{
        ~"quest_key" => Key,
        ~"title" => ~"Via ops",
        ~"counter" => ~"kills",
        ~"target" => 1,
        ~"period" => ~"none"
    }.

ops_ctx() ->
    #{
        actor => #{
            id => ~"op-1",
            display => ~"operator",
            source => static_secret,
            caps => [read, player_data, config],
            attested => false
        },
        extension => ~"quests",
        action => ~"define"
    }.

%%====================================================================
%% Helpers
%%====================================================================

load(App) ->
    case application:load(App) of
        ok -> ok;
        {error, {already_loaded, App}} -> ok
    end.

spec(Key, Counter, Target) ->
    #{
        quest_key => Key,
        title => Key,
        counter => Counter,
        target => Target,
        period => ~"none",
        reward_currency => ~"gold",
        reward_amount => 100
    }.

%% A fresh player per case, so no case can see another's progress rows.
player(_Config) ->
    create_player().

create_player() ->
    Username = <<"quests_", (asobi_id:rand_suffix(8))/binary>>,
    CS = kura_changeset:cast(
        asobi_player,
        #{},
        #{username => Username, hashed_password => ~"not-a-real-hash"},
        [username, hashed_password]
    ),
    {ok, #{id := PlayerId}} = asobi_repo:insert(CS),
    PlayerId.

%% Bypasses asobi_quests:define/1, which would invalidate the cache.
insert_quest(Spec) ->
    {ok, _} = asobi_repo:insert(asobi_quest:changeset(#{}, Spec)),
    ok.

balance(PlayerId) ->
    case asobi_economy:get_wallets(PlayerId) of
        {ok, Wallets} ->
            case [B || #{currency := ~"gold", balance := B} <- Wallets] of
                [Balance] -> Balance;
                [] -> 0
            end;
        _ ->
            0
    end.

counter_of(PlayerId, QuestKey) ->
    {ok, #{id := QuestId}} = asobi_quests:fetch(QuestKey),
    Query = where_all(kura_query:from(asobi_quest_progress), [
        {player_id, PlayerId}, {quest_id, QuestId}
    ]),
    {ok, Rows} = asobi_repo:all(Query),
    case [C || #{counter := C, period_key := K} <- Rows, K =:= current_key(QuestKey)] of
        [Counter] -> Counter;
        [] -> 0
    end.

current_key(QuestKey) ->
    {ok, Quest} = asobi_quests:fetch(QuestKey),
    asobi_quests_period:key(maps:get(period, Quest)).

progress_rows(PlayerId) ->
    Query = kura_query:where(kura_query:from(asobi_quest_progress), {player_id, PlayerId}),
    {ok, Rows} = asobi_repo:all(Query),
    length(Rows).

insert_progress(PlayerId, QuestKey, PeriodKey, Counter) ->
    {ok, #{id := QuestId, target := Target}} = asobi_quests:fetch(QuestKey),
    CS = kura_changeset:cast(
        asobi_quest_progress,
        #{},
        #{
            player_id => PlayerId,
            quest_id => QuestId,
            period_key => PeriodKey,
            counter => Counter,
            target => Target
        },
        [player_id, quest_id, period_key, counter, target]
    ),
    {ok, _} = asobi_repo:insert(CS),
    ok.

where_all(Query, []) ->
    Query;
where_all(Query, [Condition | Rest]) ->
    where_all(kura_query:where(Query, Condition), Rest).

table_exists(Table) ->
    SQL = ~"SELECT to_regclass($1::text) IS NOT NULL AS present",
    {ok, [#{present := Present}]} = kura_repo_worker:query(asobi_repo, SQL, [Table]),
    Present.

cascading_columns(Table) ->
    SQL = [
        ~"SELECT a.attname AS column_name FROM pg_constraint c",
        ~" JOIN pg_class t ON t.oid = c.conrelid",
        ~" JOIN pg_attribute a ON a.attrelid = t.oid AND a.attnum = c.conkey[1]",
        ~" WHERE t.relname = $1::text AND c.contype = 'f' AND c.confdeltype = 'c'",
        ~" ORDER BY a.attname"
    ],
    {ok, Rows} = kura_repo_worker:query(asobi_repo, SQL, [Table]),
    [Name || #{column_name := Name} <- Rows].

index_of(Element, List) ->
    length(lists:takewhile(fun(E) -> E =/= Element end, List)).

active_count(Counter) ->
    {ok, Quests} = asobi_quests:active_for(Counter),
    length(Quests).

is_ok({ok, _}) -> true;
is_ok(_) -> false.

stop_cache() ->
    case erlang:whereis(asobi_quests_cache) of
        undefined -> ok;
        Pid when is_pid(Pid) -> gen_server:stop(Pid)
    end.

wait_for(Predicate) ->
    wait_for(Predicate, 100).

wait_for(_Predicate, 0) ->
    timeout;
wait_for(Predicate, Attempts) ->
    case Predicate() of
        true ->
            ok;
        false ->
            timer:sleep(50),
            wait_for(Predicate, Attempts - 1)
    end.
