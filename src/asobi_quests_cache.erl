-module(asobi_quests_cache).
-moduledoc """
The active definitions, in ETS, so `progress/3` does not query for them.

`game.quests.progress(player, "kills", 1)` runs on a gameplay event. Reading
the definition table on every kill would put a query on the hottest path an
extension has, to fetch rows that change when an operator edits a quest and
otherwise never.

This is also where the library-application shape bites. With no `mod` in the
`.app.src` there is no `start/2`, so the ETS table is created in this
process's `init/1` and every reader has to cope with there being no loaded set
- before `init/1` has run at all, between it and the first load finishing, and
after this extension has burned its restart budget and gone dark. Readers fall
back to the database rather than crashing the caller.

A load failure does not crash either. Under `asobi_extension_child_sup` a
crash loop ends with the whole extension dark and staying dark, so a database
that is briefly unreachable at boot must not be fatal: the load logs, keeps
the last good contents, and retries.
""".

-behaviour(gen_server).

-include_lib("kernel/include/logger.hrl").

-export([start_link/0, for_counter/1, by_key/1, invalidate/0, loaded/0]).
-export([init/1, handle_call/3, handle_cast/2, handle_continue/2, handle_info/2, terminate/2]).

-define(TABLE, ?MODULE).
%% Present only while the table holds a complete load. Absent before the first
%% one finishes and for the duration of every reload, so a reader never sees a
%% half-written set - it falls back to the database instead.
-define(STATUS, {status, loaded}).
-define(DEFAULT_REFRESH_MS, 60_000).
-define(RETRY_MS, 5_000).

-type state() :: #{timer := reference() | undefined}.

-doc false.
-spec start_link() -> gen_server:start_ret().
start_link() ->
    gen_server:start_link({local, ?MODULE}, ?MODULE, [], []).

-doc "Active definitions listening for `Counter`.".
-spec for_counter(binary()) -> {ok, [asobi_quests:quest()]} | {error, term()}.
for_counter(Counter) when is_binary(Counter) ->
    case loaded() of
        false -> from_db(fun(Quests) -> [Q || Q <- Quests, counter_of(Q) =:= Counter] end);
        true -> {ok, [Quest || {_Key, Quest} <- ets:lookup(?TABLE, {counter, Counter})]}
    end.

-doc "One definition by key, active or not.".
-spec by_key(binary()) -> {ok, asobi_quests:quest()} | {error, not_found}.
by_key(QuestKey) when is_binary(QuestKey) ->
    case loaded() andalso ets:lookup(?TABLE, {key, QuestKey}) of
        [{_Key, Quest}] ->
            {ok, Quest};
        _ ->
            %% A miss is not proof of absence: an inactive quest is never
            %% cached, and a claim on one still has to find it.
            case asobi_repo:all(by_key_query(QuestKey)) of
                {ok, [Quest]} -> {ok, Quest};
                _ -> {error, not_found}
            end
    end.

-doc "Reload on the next message. Called after any definition write.".
-spec invalidate() -> ok.
invalidate() ->
    case erlang:whereis(?MODULE) of
        undefined -> ok;
        _ -> gen_server:cast(?MODULE, reload)
    end.

-doc """
Whether the cache holds a complete set.

False when the extension is not supervised at all, false between `init/1`
creating the table and the first load finishing, and false during a reload.
Every one of those is a state in which a reader must go to the database.
""".
-spec loaded() -> boolean().
loaded() ->
    ets:whereis(?TABLE) =/= undefined andalso ets:lookup(?TABLE, ?STATUS) =/= [].

%%====================================================================
%% gen_server
%%====================================================================

-doc false.
-spec init([]) -> {ok, state(), {continue, load}}.
init([]) ->
    _ = ets:new(?TABLE, [named_table, bag, protected, {read_concurrency, true}]),
    {ok, #{timer => undefined}, {continue, load}}.

-doc false.
-spec handle_continue(load, state()) -> {noreply, state()}.
handle_continue(load, State) ->
    {noreply, load(State)}.

-doc false.
-spec handle_cast(reload, state()) -> {noreply, state()}.
handle_cast(reload, State) ->
    {noreply, load(State)};
handle_cast(_Request, State) ->
    {noreply, State}.

-doc false.
-spec handle_info(reload | term(), state()) -> {noreply, state()}.
handle_info(reload, State) ->
    {noreply, load(State)};
handle_info(_Message, State) ->
    {noreply, State}.

-doc false.
-spec handle_call(term(), gen_server:from(), state()) -> {reply, ok, state()}.
handle_call(_Request, _From, State) ->
    {reply, ok, State}.

-doc false.
-spec terminate(term(), state()) -> ok.
terminate(_Reason, #{timer := Timer}) ->
    _ = cancel(Timer),
    ok.

%%====================================================================
%% Internal
%%====================================================================

load(#{timer := Timer} = State) ->
    _ = cancel(Timer),
    true = ets:delete(?TABLE, ?STATUS),
    case asobi_repo:all(active_query()) of
        {ok, Quests} ->
            true = ets:delete_all_objects(?TABLE),
            true = ets:insert(?TABLE, entries(Quests)),
            true = ets:insert(?TABLE, {?STATUS, true}),
            State#{timer => erlang:send_after(refresh_ms(), self(), reload)};
        {error, Reason} ->
            ?LOG_WARNING(#{
                msg => ~"quests_cache_load_failed",
                reason => Reason,
                detail => ~"keeping the previous definitions and retrying"
            }),
            State#{timer => erlang:send_after(?RETRY_MS, self(), reload)}
    end.

entries(Quests) ->
    [{{counter, counter_of(Q)}, Q} || Q <- Quests] ++
        [{{key, maps:get(quest_key, Q)}, Q} || Q <- Quests].

counter_of(Quest) ->
    maps:get(counter, Quest).

cancel(undefined) -> ok;
cancel(Timer) -> erlang:cancel_timer(Timer).

refresh_ms() ->
    case application:get_env(asobi_quests, refresh_interval_ms, ?DEFAULT_REFRESH_MS) of
        Ms when is_integer(Ms), Ms > 0 -> Ms;
        _ -> ?DEFAULT_REFRESH_MS
    end.

from_db(Filter) ->
    case asobi_repo:all(active_query()) of
        {ok, Quests} -> {ok, Filter(Quests)};
        {error, _} = Error -> Error
    end.

active_query() ->
    kura_query:order_by(
        kura_query:where(kura_query:from(asobi_quest), {active, true}),
        [{quest_key, asc}]
    ).

by_key_query(QuestKey) ->
    kura_query:where(kura_query:from(asobi_quest), {quest_key, QuestKey}).
