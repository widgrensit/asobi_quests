-module(asobi_quests).
-moduledoc """
The domain. Plain Erlang over `asobi_repo`, knowing nothing about Lua, RPC or
HTTP - each of those is a thin adapter over this module.

## The counter

asobi has no counter primitive, so quests ships one. A quest names a counter
and a target; a game script reports raw events (`"kills"`, `+1`) and never
mentions a quest. `progress/3` fans one report out to every active quest
listening for that counter, in the caller's current period.

The increment is a single `INSERT ... ON CONFLICT DO UPDATE SET counter =
counter + EXCLUDED.counter` statement, so two match processes reporting a kill
in the same millisecond cannot lose one. It cannot be expressed through
`asobi_repo`: `update_all/2` sets literal values and kura's `on_conflict`
replaces rather than accumulates, so the statement goes through
`kura_repo_worker:query/3`. See the gap note in the README.

## Completion and claiming

`completed_at` is stamped by the same statement that crosses the target, and
`COALESCE` keeps the first stamp: a quest completes once even if the counter
keeps climbing.

`claim/2` is a guarded `UPDATE ... WHERE completed_at IS NOT NULL AND
claimed_at IS NULL`. Postgres decides the winner of a double-claim race, so
the reward is granted by whichever call updated a row and the other is told
`already_claimed` without reading anything first.
""".

-include_lib("kura/include/kura.hrl").
-include_lib("kernel/include/logger.hrl").

-export([define/1, deactivate/1, fetch/1, active/0, active_for/1]).
-export([progress/3, status/1, claim/2]).
-export([purge_expired/1]).

-doc "A quest definition as stored in `quests`, with atom keys (see `m:asobi_quest`).".
-type quest() :: map().
-doc "What `progress/3` returns for each quest it advanced.".
-type advance() :: #{
    quest_key := binary(),
    counter := non_neg_integer(),
    target := pos_integer(),
    completed := boolean(),
    newly_completed := boolean(),
    claimed := boolean()
}.
-doc "One quest's state for one player in the current period, as `status/1` returns it.".
-type state() :: #{
    quest_key := binary(),
    title := binary(),
    counter_name := binary(),
    period := asobi_quests_period:period(),
    period_key := binary(),
    counter := non_neg_integer(),
    target := pos_integer(),
    completed := boolean(),
    claimed := boolean(),
    reward_currency := binary() | undefined,
    reward_amount := non_neg_integer()
}.

-export_type([quest/0, advance/0, state/0]).

-define(ABORT, asobi_quests_abort).

%%====================================================================
%% Definitions
%%====================================================================

-doc """
Create or update a definition, keyed on `quest_key`.

Idempotent on purpose: a game script declares its quests from `init()`, which
runs on every match or world boot, so calling this a thousand times has to
converge on one row.
""".
-spec define(map()) -> {ok, quest()} | {error, term()}.
define(Params) when is_map(Params) ->
    case normalise_key(Params) of
        {ok, Key, Normalised} ->
            Result =
                case lookup(Key) of
                    {ok, Existing} ->
                        asobi_repo:update(asobi_quest:changeset(Existing, Normalised));
                    {error, not_found} ->
                        asobi_repo:insert(asobi_quest:changeset(#{}, Normalised))
                end,
            invalidate(Result);
        {error, _} = Error ->
            Error
    end.

-doc "Deactivate a definition. Progress rows survive; a deactivated quest simply stops advancing.".
-spec deactivate(binary()) -> ok | {error, term()}.
deactivate(QuestKey) when is_binary(QuestKey) ->
    case lookup(QuestKey) of
        {ok, Quest} ->
            CS = asobi_quest:changeset(Quest, #{active => false}),
            case invalidate(asobi_repo:update(CS)) of
                {ok, _} -> ok;
                {error, _} = Error -> Error
            end;
        {error, _} = Error ->
            Error
    end.

-doc "One definition by key. Reads the cache, falling back to the database.".
-spec fetch(binary()) -> {ok, quest()} | {error, not_found}.
fetch(QuestKey) when is_binary(QuestKey) ->
    asobi_quests_cache:by_key(QuestKey).

-doc "Every active definition.".
-spec active() -> {ok, [quest()]} | {error, term()}.
active() ->
    asobi_repo:all(active_query()).

-doc "Every active definition listening for `Counter`.".
-spec active_for(binary()) -> {ok, [quest()]} | {error, term()}.
active_for(Counter) when is_binary(Counter) ->
    asobi_quests_cache:for_counter(Counter).

%%====================================================================
%% Progress
%%====================================================================

-doc """
Report `Amount` of `Counter` for a player, advancing every quest listening.

Returns one entry per quest advanced, so a caller that wants to announce a
completion reads `newly_completed` rather than diffing anything itself. An
unknown counter is not an error: it means no quest cares yet.
""".
-spec progress(binary(), binary(), pos_integer()) -> {ok, [advance()]} | {error, term()}.
progress(PlayerId, Counter, Amount) when
    is_binary(PlayerId), is_binary(Counter), is_integer(Amount), Amount > 0
->
    case active_for(Counter) of
        {ok, []} ->
            {ok, []};
        {ok, Quests} ->
            Results = [advance(PlayerId, Quest, Amount) || Quest <- Quests],
            case [Reason || {error, Reason} <- Results] of
                [] -> {ok, [Advance || {ok, Advance} <- Results]};
                [Reason | _] -> {error, Reason}
            end;
        {error, _} = Error ->
            Error
    end;
progress(_PlayerId, _Counter, _Amount) ->
    {error, invalid_progress}.

-doc """
Every active quest's state for a player, in the player's current period.

One query for the definitions and one for the progress rows, composed in
Erlang. A join would have to express "the row whose period_key is the one this
quest's period resolves to right now", which is per-quest and not a constant.
""".
-spec status(binary()) -> {ok, [state()]} | {error, term()}.
status(PlayerId) when is_binary(PlayerId) ->
    case active() of
        {ok, []} ->
            {ok, []};
        {ok, Quests} ->
            case rows_for(PlayerId, Quests) of
                {ok, Rows} -> {ok, [state(Quest, Rows) || Quest <- Quests]};
                {error, _} = Error -> Error
            end;
        {error, _} = Error ->
            Error
    end.

%%====================================================================
%% Claiming
%%====================================================================

-doc """
Claim a completed quest's reward.

The whole thing is one transaction: the guarded claim update and the economy
grant commit together or not at all, so a grant that fails cannot leave a
quest marked claimed and unpaid.
""".
-spec claim(binary(), binary()) ->
    {ok, #{quest_key := binary(), currency := binary() | undefined, amount := non_neg_integer()}}
    | {error, quest_not_found | not_completed | already_claimed | term()}.
claim(PlayerId, QuestKey) when is_binary(PlayerId), is_binary(QuestKey) ->
    case fetch(QuestKey) of
        {error, not_found} ->
            {error, quest_not_found};
        {ok, Quest} ->
            %% pgo rolls a transaction back on an exception and commits on any
            %% return value, including {error, _}. So a refused claim throws.
            try asobi_repo:transaction(fun() -> claim_txn(PlayerId, Quest) end) of
                Result -> claimed(Result)
            catch
                throw:{?ABORT, Reason} -> {error, Reason}
            end
    end.

%% asobi_repo:transaction/1 is specced to return term(); it returns what
%% claim_txn/2 returns.
-spec claimed(dynamic()) ->
    {ok, #{quest_key := binary(), currency := binary() | undefined, amount := non_neg_integer()}}
    | {error, term()}.
claimed({ok, _} = Ok) -> Ok;
claimed({error, _} = Error) -> Error;
claimed(Other) -> {error, {unexpected_transaction_result, Other}}.

claim_txn(PlayerId, #{id := QuestId, quest_key := Key} = Quest) ->
    Period = maps:get(period, Quest, ~"none"),
    PeriodKey = asobi_quests_period:key(Period),
    Now = calendar:universal_time(),
    Query = kura_query:where(
        kura_query:where(
            kura_query:where(
                kura_query:where(
                    kura_query:where(
                        kura_query:from(asobi_quest_progress), {player_id, PlayerId}
                    ),
                    {quest_id, QuestId}
                ),
                {period_key, PeriodKey}
            ),
            {completed_at, is_not_nil}
        ),
        {claimed_at, is_nil}
    ),
    case asobi_repo:update_all(Query, #{claimed_at => Now, updated_at => Now}) of
        {ok, 1} -> grant(PlayerId, Key, Quest);
        {ok, 0} -> throw({?ABORT, refusal(PlayerId, QuestId, PeriodKey)});
        {error, Reason} -> throw({?ABORT, Reason})
    end.

grant(_PlayerId, Key, #{reward_amount := 0}) ->
    {ok, #{quest_key => Key, currency => undefined, amount => 0}};
grant(PlayerId, Key, #{reward_currency := Currency, reward_amount := Amount}) when
    is_binary(Currency), is_integer(Amount), Amount > 0
->
    case asobi_economy:grant(PlayerId, Currency, Amount, #{reason => ~"quest_reward"}) of
        {ok, _Wallet} -> {ok, #{quest_key => Key, currency => Currency, amount => Amount}};
        {error, Reason} -> throw({?ABORT, Reason})
    end;
grant(_PlayerId, Key, _Quest) ->
    {ok, #{quest_key => Key, currency => undefined, amount => 0}}.

%% Only reached when the guarded update matched nothing, so it is off the hot
%% path and may afford a second read to say which of the three reasons it was.
refusal(PlayerId, QuestId, PeriodKey) ->
    case asobi_repo:all(progress_query(PlayerId, QuestId, PeriodKey)) of
        {ok, [#{claimed_at := Claimed}]} when Claimed =/= undefined, Claimed =/= null ->
            already_claimed;
        {ok, [_]} ->
            not_completed;
        {ok, []} ->
            not_completed;
        {error, Reason} ->
            Reason
    end.

%%====================================================================
%% Maintenance
%%====================================================================

-doc """
Delete progress rows from periods that closed more than `Days` ago.

Only recurring quests produce dead rows: a `none` quest's single row is its
lifetime record and is never expired. Called by
`m:asobi_quests_rollover_worker`.
""".
-spec purge_expired(non_neg_integer()) -> {ok, non_neg_integer()} | {error, term()}.
purge_expired(Days) when is_integer(Days), Days >= 0 ->
    Now = erlang:system_time(second),
    Keys =
        asobi_quests_period:expired_before(~"daily", Days, Now) ++
            asobi_quests_period:expired_before(~"weekly", Days, Now),
    case Keys of
        [] ->
            {ok, 0};
        _ ->
            Query = kura_query:where(
                kura_query:from(asobi_quest_progress), {period_key, in, Keys}
            ),
            asobi_repo:delete_all(Query)
    end.

%%====================================================================
%% Internal
%%====================================================================

normalise_key(#{quest_key := Key} = Params) when is_binary(Key) ->
    {ok, Key, Params};
normalise_key(#{~"quest_key" := Key} = Params) when is_binary(Key) ->
    {ok, Key, maps:from_list([{binary_to_atom(K, utf8), V} || K := V <- Params, is_binary(K)])};
normalise_key(_Params) ->
    {error, {missing, quest_key}}.

lookup(QuestKey) ->
    Query = kura_query:where(kura_query:from(asobi_quest), {quest_key, QuestKey}),
    case asobi_repo:all(Query) of
        {ok, [Quest]} -> {ok, Quest};
        {ok, []} -> {error, not_found};
        {error, _} = Error -> Error
    end.

invalidate({ok, _} = Ok) ->
    ok = asobi_quests_cache:invalidate(),
    Ok;
invalidate(Other) ->
    Other.

active_query() ->
    kura_query:order_by(
        kura_query:where(kura_query:from(asobi_quest), {active, true}),
        [{quest_key, asc}]
    ).

progress_query(PlayerId, QuestId, PeriodKey) ->
    kura_query:where(
        kura_query:where(
            kura_query:where(kura_query:from(asobi_quest_progress), {player_id, PlayerId}),
            {quest_id, QuestId}
        ),
        {period_key, PeriodKey}
    ).

rows_for(PlayerId, Quests) ->
    Keys = lists:usort([asobi_quests_period:key(maps:get(period, Q, ~"none")) || Q <- Quests]),
    Query = kura_query:where(
        kura_query:where(kura_query:from(asobi_quest_progress), {player_id, PlayerId}),
        {period_key, in, Keys}
    ),
    case asobi_repo:all(Query) of
        {ok, Rows} -> {ok, #{{maps:get(quest_id, R), maps:get(period_key, R)} => R || R <- Rows}};
        {error, _} = Error -> Error
    end.

state(Quest, Rows) ->
    #{
        id := QuestId,
        quest_key := Key,
        title := Title,
        counter := CounterName,
        target := Target
    } = Quest,
    Period = maps:get(period, Quest, ~"none"),
    PeriodKey = asobi_quests_period:key(Period),
    Row = maps:get({QuestId, PeriodKey}, Rows, #{}),
    #{
        quest_key => Key,
        title => Title,
        counter_name => CounterName,
        period => Period,
        period_key => PeriodKey,
        counter => maps:get(counter, Row, 0),
        target => Target,
        completed => is_set(maps:get(completed_at, Row, undefined)),
        claimed => is_set(maps:get(claimed_at, Row, undefined)),
        reward_currency => nullable(maps:get(reward_currency, Quest, undefined)),
        reward_amount => maps:get(reward_amount, Quest, 0)
    }.

is_set(undefined) -> false;
is_set(null) -> false;
is_set(_) -> true.

nullable(null) -> undefined;
nullable(Value) -> Value.

advance(PlayerId, #{id := QuestId, quest_key := Key, target := Target} = Quest, Amount) ->
    PeriodKey = asobi_quests_period:key(maps:get(period, Quest, ~"none")),
    Params = [asobi_id:generate(), PlayerId, QuestId, PeriodKey, Amount, Target],
    case kura_repo_worker:query(asobi_repo, increment_sql(), Params) of
        {ok, [#{counter := Counter, target := Snapshot} = Row]} ->
            {ok, #{
                quest_key => Key,
                counter => Counter,
                target => Snapshot,
                completed => maps:get(completed, Row) =:= true,
                newly_completed =>
                    Counter >= Snapshot andalso Counter - Amount < Snapshot,
                claimed => maps:get(claimed, Row) =:= true
            }};
        {ok, Rows} ->
            ?LOG_ERROR(#{msg => ~"quest_progress_upsert_unexpected", rows => length(Rows)}),
            {error, progress_failed};
        {error, Reason} ->
            {error, Reason}
    end.

%% One statement, so a concurrent report cannot read-modify-write over
%% another. The `target` column is written once, at insert, and never
%% refreshed: retuning a live quest must not un-complete the players who
%% already finished it, which would let them claim a second reward.
increment_sql() ->
    Table = asobi_quest_progress:table(),
    <<
        "INSERT INTO ",
        Table/binary,
        " (id, player_id, quest_id, period_key, counter, target,"
        " completed_at, inserted_at, updated_at) VALUES"
        " ($1::uuid, $2::uuid, $3::uuid, $4::text, $5::bigint, $6::bigint,"
        " CASE WHEN $5::bigint >= $6::bigint THEN now() ELSE NULL END, now(), now())"
        " ON CONFLICT (player_id, quest_id, period_key) DO UPDATE SET"
        " counter = ",
        Table/binary,
        ".counter + EXCLUDED.counter,"
        " completed_at = COALESCE(",
        Table/binary,
        ".completed_at, CASE WHEN ",
        Table/binary,
        ".counter + EXCLUDED.counter >= ",
        Table/binary,
        ".target THEN now() ELSE NULL END),"
        " updated_at = now()"
        " RETURNING counter, target, (completed_at IS NOT NULL) AS completed,"
        " (claimed_at IS NOT NULL) AS claimed"
    >>.
