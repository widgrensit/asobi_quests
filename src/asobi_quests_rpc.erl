-module(asobi_quests_rpc).
-moduledoc """
The `quests.*` RPC methods, for game clients.

Called over the game socket as an `rpc.call` frame. The SDK spelling differs
per engine - `ws.rpc(...)` in JS, `rpc_call(...)` in Godot, `realtime:rpc(...)`
in Defold and LOVE:

```javascript
await ws.rpc("quests.list", {});
await ws.rpc("quests.claim", { quest_key: "daily_kills" });
```

Thin by design: decode params, call `m:asobi_quests`, encode. Every decision
is in the domain module, which is what makes the same implementation reachable
from Lua, from a client and from a job.

## The handler signature

Specified by core now (`m:asobi_rpc`), and this module invented it first:

```erlang
-spec claim(asobi_rpc:params(), asobi_rpc:ctx()) -> asobi_rpc:reply().
```

`{ok, map()} | {error, Code} | {error, Code, Details}`. The failure half is a
**code**, not a status and an object: both are derived from the code, and
`codes/0` on the manifest is what makes a quests code answer as itself rather
than as `internal`.

`Params` is the request's `params` object with binary keys; `Ctx` carries the
authenticated caller. **A handler never reads a player id out of `Params`** -
that would let any client claim any player's rewards.

Core also runs `asobi_readiness:guard/0` before dispatching, so the readiness
check this module used to make itself is gone.
""".

-export([list/2, claim/2]).

-doc "The authenticated caller, as core passes it to an RPC handler.".
-type ctx() :: asobi_rpc:ctx().
-doc "An RPC handler's reply: `{ok, map()}`, `{error, Code}` or `{error, Code, Details}`.".
-type result() :: asobi_rpc:reply().

-export_type([ctx/0, result/0]).

-doc "`quests.list` - every active quest's state for the calling player.".
-spec list(map(), ctx()) -> result().
list(_Params, Ctx) ->
    case player(Ctx) of
        {ok, PlayerId} ->
            case asobi_quests:status(PlayerId) of
                {ok, States} -> {ok, #{~"quests" => [render(S) || S <- States]}};
                {error, Reason} -> failed(Reason, #{})
            end;
        error ->
            failed(invalid_params, #{~"field" => ~"player_id"})
    end.

-doc "`quests.claim` - claim a completed quest's reward for the calling player.".
-spec claim(map(), ctx()) -> result().
claim(Params, Ctx) ->
    case {player(Ctx), Params} of
        {{ok, PlayerId}, #{~"quest_key" := QuestKey}} when is_binary(QuestKey) ->
            case asobi_quests:claim(PlayerId, QuestKey) of
                {ok, #{currency := Currency, amount := Amount}} ->
                    {ok, #{
                        ~"quest_key" => QuestKey,
                        ~"currency" => Currency,
                        ~"amount" => Amount
                    }};
                {error, Reason} ->
                    failed(Reason, #{~"quest_key" => QuestKey})
            end;
        _ ->
            failed(invalid_params, #{~"field" => ~"quest_key"})
    end.

%%====================================================================
%% Internal
%%====================================================================

player(#{player_id := PlayerId}) when is_binary(PlayerId), PlayerId =/= ~"" -> {ok, PlayerId};
player(_Ctx) -> error.

failed(Reason, Details) ->
    {error, code_for(Reason), Details}.

code_for(quest_not_found) -> ~"quests.not_found";
code_for(not_found) -> ~"quests.not_found";
code_for(not_completed) -> ~"quests.not_completed";
code_for(already_claimed) -> ~"quests.already_claimed";
code_for(invalid_progress) -> ~"quests.invalid_params";
code_for(invalid_params) -> ~"quests.invalid_params";
code_for({missing, _Field}) -> ~"quests.invalid_params";
code_for(_Reason) -> ~"quests.failed".

render(State) ->
    #{
        ~"quest_key" => maps:get(quest_key, State),
        ~"title" => maps:get(title, State),
        ~"counter" => maps:get(counter, State),
        ~"target" => maps:get(target, State),
        ~"period" => maps:get(period, State),
        ~"completed" => maps:get(completed, State),
        ~"claimed" => maps:get(claimed, State),
        ~"reward_currency" => maps:get(reward_currency, State),
        ~"reward_amount" => maps:get(reward_amount, State)
    }.
