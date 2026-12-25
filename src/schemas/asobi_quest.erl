-module(asobi_quest).
-moduledoc """
A quest definition: what to count, how far, over which window, for what.

A definition is data, not code. A game declares one from Lua
(`game.quests.define`) or an operator posts one over RPC, and it lives in
`quests` until it is deactivated. Nothing here is per-player; that is
`m:asobi_quest_progress`.

`counter` is the name a quest listens for. `game.quests.progress(player,
"kills", 1)` advances every active quest whose `counter` is `kills`, so one
call from a game script can move a daily, a weekly and a lifetime quest at
once without the script knowing any of them exist.
""".
-behaviour(kura_schema).

-include_lib("kura/include/kura.hrl").

-export([table/0, fields/0, indexes/0, generate_id/0]).
-export([changeset/2]).

-doc false.
-spec table() -> binary().
table() -> ~"quests".

-doc false.
-spec fields() -> [#kura_field{}].
fields() ->
    [
        #kura_field{name = id, type = uuid, primary_key = true, nullable = false},
        #kura_field{name = quest_key, type = string, nullable = false},
        #kura_field{name = title, type = string, nullable = false},
        #kura_field{name = description, type = text},
        #kura_field{name = counter, type = string, nullable = false},
        #kura_field{name = target, type = bigint, nullable = false},
        #kura_field{name = period, type = string, nullable = false, default = ~"none"},
        #kura_field{name = reward_currency, type = string},
        #kura_field{name = reward_amount, type = bigint, nullable = false, default = 0},
        #kura_field{name = active, type = boolean, nullable = false, default = true},
        #kura_field{name = metadata, type = jsonb, default = #{}},
        #kura_field{name = inserted_at, type = utc_datetime, nullable = false},
        #kura_field{name = updated_at, type = utc_datetime, nullable = false}
    ].

-doc false.
-spec indexes() -> [{[atom()], map()}].
indexes() ->
    [
        {[quest_key], #{unique => true}},
        {[counter, active], #{}}
    ].

-doc false.
-spec generate_id() -> binary().
generate_id() -> asobi_id:generate().

-doc """
Cast and validate a definition.

`reward_amount > 0` without a `reward_currency` is rejected: it reads as a
reward and pays nothing, and the claim path would have no currency to grant.
""".
-spec changeset(map(), map()) -> #kura_changeset{}.
changeset(Data, Params) ->
    CS0 = kura_changeset:cast(?MODULE, Data, Params, [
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
    ]),
    CS1 = kura_changeset:validate_required(CS0, [quest_key, title, counter, target]),
    CS2 = kura_changeset:validate_length(CS1, quest_key, [{min, 1}, {max, 64}]),
    CS3 = kura_changeset:validate_format(CS2, quest_key, ~"^[a-zA-Z0-9_.-]+$"),
    CS4 = kura_changeset:validate_length(CS3, counter, [{min, 1}, {max, 64}]),
    CS5 = kura_changeset:validate_format(CS4, counter, ~"^[a-zA-Z0-9_.-]+$"),
    CS6 = kura_changeset:validate_number(CS5, target, [{greater_than, 0}]),
    CS7 = kura_changeset:validate_inclusion(CS6, period, asobi_quests_period:periods()),
    validate_reward(CS7).

validate_reward(CS) ->
    Amount = kura_changeset:get_field(CS, reward_amount, 0),
    Currency = kura_changeset:get_field(CS, reward_currency, undefined),
    case {Amount, Currency} of
        {A, undefined} when is_integer(A), A > 0 ->
            kura_changeset:add_error(
                CS, reward_currency, ~"is required when reward_amount is positive"
            );
        _ ->
            CS
    end.
