-module(asobi_quests_period).
-moduledoc """
Which window a quest counts in, and the key that names it.

Three periods. `none` counts forever and keys every row `all`; `daily` and
`weekly` cut the count at a UTC boundary and key the row by the window it
falls in, so a new window simply finds no row and starts at zero. Nothing has
to run at midnight for a daily quest to reset - the key changing is the reset.

UTC, not a per-deployment timezone. A rollover boundary that moves with a
configuration change would silently hand every player a second daily reward
on the day it moved.
""".

-export([periods/0, key/1, key/2, expired_before/3]).

-doc "A period name: `none`, `daily` or `weekly`.".
-type period() :: binary().
-export_type([period/0]).

-define(NONE_KEY, ~"all").

-doc """
The periods a quest definition may declare.

```erlang
1> asobi_quests_period:periods().
[<<"none">>,<<"daily">>,<<"weekly">>]
```
""".
-spec periods() -> [period(), ...].
periods() ->
    [~"none", ~"daily", ~"weekly"].

-doc "The period key for `Period` right now.".
-spec key(period()) -> binary().
key(Period) ->
    key(Period, erlang:system_time(second)).

-doc """
The period key for `Period` at `Seconds` (a UTC POSIX timestamp).

`daily` is `YYYY-MM-DD`; `weekly` is `YYYY-Www` on the ISO-8601 week, which is
the only week numbering where the key of a Monday and the key of the following
Sunday agree.

```erlang
1> asobi_quests_period:key(~"daily", 1767225600).
<<"2026-01-01">>
2> asobi_quests_period:key(~"weekly", 1767225600).
<<"2026-W01">>
3> asobi_quests_period:key(~"none", 1767225600).
<<"all">>
```
""".
-spec key(period(), integer()) -> binary().
key(~"daily", Seconds) ->
    {{Y, M, D}, _} = to_datetime(Seconds),
    iolist_to_binary(io_lib:format("~4..0b-~2..0b-~2..0b", [Y, M, D]));
key(~"weekly", Seconds) ->
    {Date, _} = to_datetime(Seconds),
    {Y, W} = calendar:iso_week_number(Date),
    iolist_to_binary(io_lib:format("~4..0b-W~2..0b", [Y, W]));
key(_Period, _Seconds) ->
    ?NONE_KEY.

-doc """
The keys of every window of `Period` that closed more than `Days` ago, from
the perspective of `Seconds`.

Used by the rollover worker to delete progress nobody can advance or claim any
more. Returned as a bounded list of exact keys rather than a `<` comparison,
because the keys of two periods do not sort against each other:
`2026-W01` is lexically less than `2026-01-05`, so a single string
inequality over the whole table would delete live weekly rows.

```erlang
1> lists:last(asobi_quests_period:expired_before(~"daily", 7, 1767225600)).
<<"2025-12-25">>
2> asobi_quests_period:expired_before(~"none", 7, 1767225600).
[]
```
""".
-spec expired_before(period(), non_neg_integer(), integer()) -> [binary()].
expired_before(~"daily", Days, Seconds) ->
    Current = key(~"daily", Seconds),
    lists:usort([
        K
     || N <- lists:seq(Days, Days + 365),
        K <- [key(~"daily", Seconds - N * 86400)],
        K =/= Current
    ]);
expired_before(~"weekly", Days, Seconds) ->
    Current = key(~"weekly", Seconds),
    lists:usort([
        K
     || N <- lists:seq(Days, Days + 365),
        K <- [key(~"weekly", Seconds - N * 86400)],
        K =/= Current
    ]);
expired_before(_Period, _Days, _Seconds) ->
    [].

to_datetime(Seconds) ->
    calendar:system_time_to_universal_time(Seconds, second).
