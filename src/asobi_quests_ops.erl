-module(asobi_quests_ops).
-moduledoc """
The `quests` operator actions, for the ops plane.

```
POST /api/v1/ops/ext/quests/define
```

Defining a quest is an operator action, not a player one. It used to be
exported and deliberately left off the manifest, because `rpc/0` authenticates
the caller as a *player* and there was no way to say "operator only" - the gap
this repo filed as number 8. `ops/0` is the answer: the action declares the
`config` capability class, core resolves an operator identity and checks that
class before this module runs, and core writes the audit row naming who asked.

The handler shape is the RPC one, unchanged, so there is nothing new to learn:
`(Params, Ctx)` returning `{ok, map()} | {error, Code} | {error, Code, Details}`.
`Params` is the decoded request body; `Ctx` carries the actor rather than a
player.
""".

-export([define/2]).

-doc "`define` - create or update a definition.".
-spec define(map(), asobi_ops_extension:ctx()) -> asobi_rpc:reply().
define(Params, _Ctx) when is_map(Params) ->
    case asobi_quests:define(Params) of
        {ok, Quest} ->
            {ok, #{~"quest_key" => maps:get(quest_key, Quest)}};
        {error, {missing, Field}} when is_atom(Field) ->
            {error, ~"quests.invalid_params", #{~"field" => atom_to_binary(Field, utf8)}};
        {error, read_only} ->
            {error, ~"quests.invalid_definition"};
        {error, _Reason} ->
            {error, ~"quests.failed"}
    end.
