-module(asobi_quests_rollover_worker).
-moduledoc """
Deletes progress rows from windows nobody can advance or claim any more.

Nothing has to run for a daily quest to reset - the period key changing is the
reset (see `m:asobi_quests_period`). This exists only so `quest_progress` does
not grow one row per player per quest per day forever.

Discovered by nothing and registered nowhere: shigoto resolves the worker
module named on the job row, so a background job in an extension needs no
manifest entry at all. This is the one part of the extension contract that
already worked before the contract existed.

Enqueue it from the host, on whatever schedule suits:

```erlang
asobi_quests_rollover_worker:enqueue(#{retain_days => 30}).
```
""".
-behaviour(shigoto_worker).

-include_lib("kernel/include/logger.hrl").

-export([perform/1, queue/0, max_attempts/0]).
-export([enqueue/1]).

-define(DEFAULT_RETAIN_DAYS, 30).

-doc false.
-spec queue() -> binary().
queue() -> ~"quests".

-doc false.
-spec max_attempts() -> pos_integer().
max_attempts() -> 3.

-doc """
Insert a rollover job on the `quests` queue.

`retain_days` in `Args` (atom or binary key) sets how many days a closed window
is kept; without it the `asobi_quests` `retain_days` application environment
applies, defaulting to 30.
""".
-spec enqueue(map()) -> {ok, term()} | {error, term()}.
enqueue(Args) when is_map(Args) ->
    shigoto:insert(#{worker => ?MODULE, args => Args}).

-doc false.
-spec perform(map()) -> ok | {error, term()}.
perform(Args) ->
    Days = retain_days(Args),
    case asobi_quests:purge_expired(Days) of
        {ok, Deleted} ->
            ?LOG_INFO(#{msg => ~"quests_rollover", deleted => Deleted, retain_days => Days}),
            ok;
        {error, Reason} ->
            {error, Reason}
    end.

retain_days(#{retain_days := Days}) when is_integer(Days), Days >= 0 -> Days;
retain_days(#{~"retain_days" := Days}) when is_integer(Days), Days >= 0 -> Days;
retain_days(_Args) -> application:get_env(asobi_quests, retain_days, ?DEFAULT_RETAIN_DAYS).
