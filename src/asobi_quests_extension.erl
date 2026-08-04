-module(asobi_quests_extension).
-moduledoc """
What core cannot discover about this extension.

Everything else is found without a declaration: the two schemas and the
migration by module name, the shigoto worker by the job row naming it, and the
domain module by other code calling it.

`rebar3 asobi check` validates this against every other installed extension.
""".
-behaviour(asobi_extension).

-export([info/0, rpc/0, lua/0, sup/0, owns/0]).

-spec info() -> asobi_extension:info().
info() ->
    #{name => quests, extension_version => 1}.

-spec rpc() -> asobi_extension:rpc().
rpc() ->
    #{
        ~"quests.list" => {asobi_quests_rpc, list, 2},
        ~"quests.claim" => {asobi_quests_rpc, claim, 2}
    }.

%% `args` and `mfa` arity agree on every binding. The contract does not
%% require it - `asobi_extensions:is_lua_binding/2` never compares them, and
%% the fixture in core ships `status` with one arg and arity 2 - but a
%% dispatcher that decodes `args` and applies `mfa` has no other reading.
-spec lua() -> asobi_extension:lua().
lua() ->
    #{
        ~"quests" => #{
            ~"define" => #{
                mfa => {asobi_quests_lua, define, 1},
                args => [table],
                effects => write,
                vms => [match, world]
            },
            ~"progress" => #{
                mfa => {asobi_quests_lua, progress, 3},
                args => [binary, binary, number],
                effects => write,
                vms => [match, world, zone]
            },
            ~"status" => #{
                mfa => {asobi_quests_lua, status, 1},
                args => [binary],
                effects => none,
                vms => [match, world, zone, bot]
            },
            ~"claim" => #{
                mfa => {asobi_quests_lua, claim, 2},
                args => [binary, binary],
                effects => write,
                vms => [match, world]
            }
        }
    }.

%% One child: the definition cache. It is a library application with no `mod`,
%% so this is the only place its process can be started, and its ETS table is
%% created in the child's own init/1 rather than in a start/2 that does not
%% exist.
-spec sup() -> [supervisor:child_spec()].
sup() ->
    [
        #{
            id => asobi_quests_cache,
            start => {asobi_quests_cache, start_link, []},
            restart => permanent,
            shutdown => 5000,
            type => worker,
            modules => [asobi_quests_cache]
        }
    ].

-spec owns() -> asobi_extension:owns().
owns() ->
    #{
        tables => [~"quests", ~"quest_progress"],
        rpc => [~"quests"],
        lua => [~"quests"],
        queues => [~"quests"]
    }.
