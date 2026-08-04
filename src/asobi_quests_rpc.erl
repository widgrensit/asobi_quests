-module(asobi_quests_rpc).
-moduledoc """
The `quests.*` RPC methods, for game clients.

```
asobi.rpc("quests.list",  {})
asobi.rpc("quests.claim", { quest_key = "daily_kills" })
```

Thin by design: decode params, call `m:asobi_quests`, encode. Every decision
is in the domain module, which is what makes the same implementation reachable
from Lua, from a client and from a job.

## The handler signature is assumed, not specified

The `rpc` callback of `m:asobi_extension` maps a method to an `mfa()` and nothing states what
the two arguments are, because the dispatcher does not exist yet: there is no
`rpc.call` handler anywhere in core, and `asobi_readiness`' own moduledoc says
so. The convention implemented here is:

```erlang
handler(Params :: map(), Ctx :: #{player_id := binary()}) ->
    {ok, map()} | {error, Status :: pos_integer(), asobi_error:object()}
```

`Params` is the request's `params` object with binary keys; `Ctx` carries the
authenticated caller. **A handler never reads a player id out of `Params`** -
that would let any client claim any player's rewards - which is exactly the
kind of rule the contract should state and does not.
""".

-export([list/2, claim/2, define/2]).

-type ctx() :: #{player_id := binary(), _ => _}.
-type result() :: {ok, map()} | {error, pos_integer(), asobi_error:object()}.

-export_type([ctx/0, result/0]).

-doc "`quests.list` - every active quest's state for the calling player.".
-spec list(map(), ctx()) -> result().
list(_Params, Ctx) ->
    guarded(fun() ->
        case player(Ctx) of
            {ok, PlayerId} ->
                case asobi_quests:status(PlayerId) of
                    {ok, States} -> {ok, #{~"quests" => [render(S) || S <- States]}};
                    {error, Reason} -> failed(Reason, #{})
                end;
            error ->
                failed(invalid_params, #{~"field" => ~"player_id"})
        end
    end).

-doc "`quests.claim` - claim a completed quest's reward for the calling player.".
-spec claim(map(), ctx()) -> result().
claim(Params, Ctx) ->
    guarded(fun() ->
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
        end
    end).

-doc """
`quests.define` - create or update a definition.

Deliberately not in `asobi_quests_extension:rpc/0`. Defining quests is an
operator action, and the RPC surface is authenticated as a *player*: there is
no capability model on the wire to distinguish the two. Exported so a host
that has its own admin path can route to it, and left off the manifest so no
client can reach it. That the contract cannot express "operator only" is a
gap, not a preference.
""".
-spec define(map(), ctx()) -> result().
define(Params, _Ctx) when is_map(Params) ->
    guarded(fun() ->
        case asobi_quests:define(Params) of
            {ok, Quest} -> {ok, #{~"quest_key" => maps:get(quest_key, Quest)}};
            {error, Reason} -> failed(Reason, #{})
        end
    end).

%%====================================================================
%% Internal
%%====================================================================

%% The route table is compiled during Nova's boot and migrations run after it,
%% from asobi_app:start/2, so an extension endpoint is reachable before its
%% tables exist. Fail closed until core says migrations finished.
guarded(Fun) ->
    case asobi_readiness:guard() of
        ok -> Fun();
        {error, Object} -> {error, 503, Object}
    end.

player(#{player_id := PlayerId}) when is_binary(PlayerId), PlayerId =/= ~"" -> {ok, PlayerId};
player(_Ctx) -> error.

failed(Reason, Details) ->
    Code = asobi_quests_error:of_reason(Reason),
    {error, asobi_quests_error:status(Code), asobi_quests_error:object(Code, Details)}.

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
