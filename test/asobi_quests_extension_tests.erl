-module(asobi_quests_extension_tests).

-include_lib("eunit/include/eunit.hrl").

manifest_test_() ->
    {setup, fun load_apps/0, [
        fun info_names_the_extension/0,
        fun check_accepts_this_extension/0,
        fun validate_accepts_the_declared_set/0,
        fun rpc_targets_are_exported/0,
        fun lua_targets_are_exported/0,
        fun lua_arity_matches_declared_args/0,
        fun owns_covers_every_derived_claim/0,
        fun owns_avoids_every_core_reserved_name/0,
        fun sup_specs_are_valid/0,
        fun error_codes_do_not_shadow_core/0,
        fun define_is_an_operator_action/0
    ]}.

load_apps() ->
    _ = application:load(asobi),
    _ = application:load(asobi_quests),
    ok.

info_names_the_extension() ->
    ?assertEqual(#{name => quests, extension_version => 1}, asobi_quests_extension:info()).

%% The same function `rebar3 asobi check` runs. If this fails the build gate
%% fails, and a boot would raise from inside Nova's route compilation.
check_accepts_this_extension() ->
    {ok, Extensions} = asobi_extensions:check(),
    ?assertMatch(
        [#{app := asobi_quests, name := quests}],
        [E || #{app := asobi_quests} = E <- Extensions]
    ).

validate_accepts_the_declared_set() ->
    {ok, Extensions} = asobi_extensions:check(),
    ?assertEqual(ok, asobi_extensions:validate(Extensions)).

rpc_targets_are_exported() ->
    [
        begin
            {module, M} = code:ensure_loaded(M),
            ?assert(erlang:function_exported(M, F, A))
        end
     || _Method := {M, F, A} <- asobi_quests_extension:rpc()
    ].

lua_targets_are_exported() ->
    [
        begin
            {module, M} = code:ensure_loaded(M),
            ?assert(erlang:function_exported(M, F, A))
        end
     || _Ns := Functions <- asobi_quests_extension:lua(),
        _Name := #{mfa := {M, F, A}} <- Functions
    ].

%% Core never checks this - `asobi_extensions` validates `args` and `mfa`
%% independently and its own fixture ships `status` with one arg and arity 2.
%% A dispatcher that decodes `args` and applies `mfa` has no other reading, so
%% the invariant is asserted here.
lua_arity_matches_declared_args() ->
    [
        ?assertEqual({Ns, Name, A}, {Ns, Name, length(Args)})
     || Ns := Functions <- asobi_quests_extension:lua(),
        Name := #{mfa := {_M, _F, A}, args := Args} <- Functions
    ].

owns_covers_every_derived_claim() ->
    Owns = asobi_quests_extension:owns(),
    RpcPrefixes = lists:usort([
        hd(binary:split(Method, ~"."))
     || Method := _ <- asobi_quests_extension:rpc()
    ]),
    LuaNamespaces = lists:usort(maps:keys(asobi_quests_extension:lua())),
    ?assertEqual([], RpcPrefixes -- maps:get(rpc, Owns)),
    ?assertEqual([], LuaNamespaces -- maps:get(lua, Owns)).

owns_avoids_every_core_reserved_name() ->
    Reserved = asobi_extension_reserved:namespaces(),
    Owns = asobi_quests_extension:owns(),
    [
        ?assertEqual(
            {Kind, []},
            {Kind, [T || T <- maps:get(Kind, Owns, []), lists:member(T, maps:get(Kind, Reserved))]}
        )
     || Kind <- asobi_extension_reserved:kinds()
    ].

sup_specs_are_valid() ->
    ?assertEqual(ok, supervisor:check_childspecs(asobi_quests_extension:sup())).

%% asobi_extension_reserved derives the reserved RPC prefixes from the domains
%% of asobi_error:codes/0, on the stated grounds that an RPC prefix and an
%% error domain are the same token. So quests minting `quests.*` codes must not
%% collide with any core code.
error_codes_do_not_shadow_core() ->
    Core = asobi_error:core_codes(),
    Declared = maps:keys(asobi_quests_extension:codes()),
    ?assert(Declared =/= []),
    [?assertNot(lists:member(Code, Core)) || Code <- Declared],
    [
        ?assertEqual({Code, ~"quests"}, {Code, hd(binary:split(Code, ~"."))})
     || Code <- Declared
    ].

%% Gap 8, closed: defining a quest is declared as an operator action with a
%% capability class, rather than exported and left off the manifest.
define_is_an_operator_action() ->
    #{~"define" := Entry} = asobi_quests_extension:ops(),
    ?assertEqual(#{method => post, mfa => {asobi_quests_ops, define, 2}, class => config}, Entry),
    ?assertNot(maps:is_key(~"quests.define", asobi_quests_extension:rpc())).
