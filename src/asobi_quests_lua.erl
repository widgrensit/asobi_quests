-module(asobi_quests_lua).
-moduledoc """
The `game.quests.*` surface, for game scripts.

```lua
function init(state)
    game.quests.define({
        quest_key = "daily_kills", title = "Ten kills",
        counter = "kills", target = 10, period = "daily",
        reward_currency = "gold", reward_amount = 100
    })
    return state
end

function on_kill(player_id, state)
    local result = game.quests.progress(player_id, "kills", 1)
    for _, q in ipairs(result.ok) do
        if q.newly_completed then
            game.broadcast("quest_complete", { player = player_id, quest = q.quest_key })
        end
    end
    return state
end
```

## The calling convention is assumed, not specified

The `lua` callback of `m:asobi_extension` declares `mfa`, `args`, `effects` and `vms`, and core
has no injector that reads it yet (`asobi_lua_api:install/2` installs exactly
`asobi_lua_surface:reserved_namespaces/0`). So the shape of these functions is
inferred from the manifest rather than from anything that calls them:

- Each function is a **plain Erlang function** of `length(args)` arguments,
  already decoded from Lua. It never sees the Luerl state, so it cannot
  encode a table itself.
- It returns `{ok, Term}` or `{error, Binary}`, which the injector is assumed
  to wrap in core's `{ ok = ... }` / `{ error = "..." }` envelope. That
  envelope is produced by `asobi_lua_api`'s unexported `wrap_result/2`, so an
  extension cannot produce it and must not try.
- Nothing carries VM context. A binding cannot know which match it was called
  from. Quests does not need it; something like `game.clans.broadcast` would.

Every one of those is a gap, not a design. See the README.
""".

-export([define/1, progress/3, status/1, claim/2]).
-export([to_params/1]).

-doc "`game.quests.define(spec)` - declare or update a quest. Idempotent.".
-spec define(map() | [{binary(), term()}]) -> {ok, map()} | {error, binary()}.
define(Spec) ->
    case to_params(Spec) of
        {ok, Params} ->
            case asobi_quests:define(Params) of
                {ok, Quest} -> {ok, #{~"quest_key" => maps:get(quest_key, Quest)}};
                {error, Reason} -> {error, reason(Reason)}
            end;
        error ->
            {error, ~"define requires a table"}
    end.

-doc "`game.quests.progress(player_id, counter, amount)` - advance every quest on that counter.".
-spec progress(binary(), binary(), number()) -> {ok, [map()]} | {error, binary()}.
progress(PlayerId, Counter, Amount) when
    is_binary(PlayerId), is_binary(Counter), is_number(Amount)
->
    case trunc(Amount) of
        N when N > 0 ->
            case asobi_quests:progress(PlayerId, Counter, N) of
                {ok, Advances} -> {ok, [render_advance(A) || A <- Advances]};
                {error, Reason} -> {error, reason(Reason)}
            end;
        _ ->
            {error, ~"amount must be a positive number"}
    end;
progress(_PlayerId, _Counter, _Amount) ->
    {error, ~"progress requires (player_id, counter, amount)"}.

-doc "`game.quests.status(player_id)` - every active quest's state for a player.".
-spec status(binary()) -> {ok, [map()]} | {error, binary()}.
status(PlayerId) when is_binary(PlayerId) ->
    case asobi_quests:status(PlayerId) of
        {ok, States} -> {ok, [render_state(S) || S <- States]};
        {error, Reason} -> {error, reason(Reason)}
    end;
status(_PlayerId) ->
    {error, ~"status requires (player_id)"}.

-doc "`game.quests.claim(player_id, quest_key)` - grant a completed quest's reward.".
-spec claim(binary(), binary()) -> {ok, map()} | {error, binary()}.
claim(PlayerId, QuestKey) when is_binary(PlayerId), is_binary(QuestKey) ->
    case asobi_quests:claim(PlayerId, QuestKey) of
        {ok, Reward} -> {ok, render_reward(Reward)};
        {error, Reason} -> {error, reason(Reason)}
    end;
claim(_PlayerId, _QuestKey) ->
    {error, ~"claim requires (player_id, quest_key)"}.

%%====================================================================
%% Internal
%%====================================================================

-doc """
Normalise a quest spec as it arrives from Lua into `m:asobi_quests` params.

Luerl decodes a Lua table to a proplist keyed by binaries, so both that and a
plain map arrive here. Exported because the translation is the whole of what
this adapter does that is worth testing without a database.
""".
-spec to_params(term()) -> {ok, map()} | error.
to_params(Spec) when is_map(Spec) ->
    {ok, atomise(Spec)};
to_params(Spec) when is_list(Spec) ->
    case
        lists:all(
            fun
                ({K, _V}) -> is_binary(K);
                (_) -> false
            end,
            Spec
        )
    of
        true -> {ok, atomise(maps:from_list(Spec))};
        false -> error
    end;
to_params(_Spec) ->
    error.

-define(FIELDS, [
    quest_key,
    title,
    description,
    counter,
    target,
    period,
    reward_currency,
    reward_amount,
    active,
    metadata
]).

%% Only the declared fields are let through, so a Lua table carrying a stray
%% key cannot reach the changeset and a typo stays a typo rather than
%% becoming a silent no-op field.
atomise(Map) ->
    maps:from_list([
        {Field, coerce(Field, Value)}
     || Field <- ?FIELDS, {ok, Value} <- [field(Map, Field)]
    ]).

field(Map, Field) ->
    case Map of
        #{Field := Value} ->
            {ok, Value};
        #{} ->
            Binary = atom_to_binary(Field, utf8),
            case Map of
                #{Binary := Value} -> {ok, Value};
                #{} -> none
            end
    end.

%% Lua has one number type, so every integer arrives as a float.
coerce(target, Value) when is_number(Value) -> trunc(Value);
coerce(reward_amount, Value) when is_number(Value) -> trunc(Value);
coerce(_Field, Value) -> Value.

render_advance(#{
    quest_key := Key,
    counter := Counter,
    target := Target,
    completed := Completed,
    newly_completed := NewlyCompleted,
    claimed := Claimed
}) ->
    #{
        ~"quest_key" => Key,
        ~"counter" => Counter,
        ~"target" => Target,
        ~"completed" => Completed,
        ~"newly_completed" => NewlyCompleted,
        ~"claimed" => Claimed
    }.

render_state(State) ->
    #{
        ~"quest_key" => maps:get(quest_key, State),
        ~"title" => maps:get(title, State),
        ~"counter_name" => maps:get(counter_name, State),
        ~"period" => maps:get(period, State),
        ~"counter" => maps:get(counter, State),
        ~"target" => maps:get(target, State),
        ~"completed" => maps:get(completed, State),
        ~"claimed" => maps:get(claimed, State),
        ~"reward_currency" => null_for_lua(maps:get(reward_currency, State)),
        ~"reward_amount" => maps:get(reward_amount, State)
    }.

render_reward(#{quest_key := Key, currency := Currency, amount := Amount}) ->
    #{
        ~"quest_key" => Key,
        ~"currency" => null_for_lua(Currency),
        ~"amount" => Amount
    }.

%% Lua has no null. A nil value simply removes the key, which is what a Lua
%% author expects from `if reward.currency then`.
null_for_lua(undefined) -> nil;
null_for_lua(Value) -> Value.

reason(Reason) when is_binary(Reason) -> Reason;
reason(Reason) when is_atom(Reason) -> atom_to_binary(Reason, utf8);
reason(Reason) -> iolist_to_binary(io_lib:format("~0p", [Reason])).
