defmodule Sqlitex.Server.StatementCacheTest do
  use ExUnit.Case

  alias Sqlitex.Server.StatementCache, as: S
  alias Sqlitex.Statement, as: Stmt

  test "basic happy path and exact LRU limit" do
    {:ok, db} = Sqlitex.open(":memory:")
    on_exit(fn -> Sqlitex.close(db) end)

    cache = S.new(db, 3)
    assert %S{cached_stmts: %{}, db: _, limit: 3} = cache
    assert map_size(cache.cached_stmts) == 0

    {cache, stmt1a} = S.prepare(cache, "SELECT 42")

    assert %Stmt{column_names: [:"42"], column_types: [nil], compiled_types: [:passthrough]} =
             stmt1a

    {cache, stmt2a} = S.prepare(cache, "SELECT 43", db_timeout: 5_000)

    assert %Stmt{column_names: [:"43"], column_types: [nil], compiled_types: [:passthrough]} =
             stmt2a

    {cache, stmt3} = S.prepare(cache, "SELECT 44")

    assert %Stmt{column_names: [:"44"], column_types: [nil], compiled_types: [:passthrough]} =
             stmt3

    assert map_size(cache.cached_stmts) == 3

    # Touch SELECT 42 so SELECT 43 becomes the LRU victim (deterministic even within same ms)
    {cache, stmt1b} = S.prepare(cache, "SELECT 42", db_timeout: 5_000)
    assert stmt1a == stmt1b
    assert map_size(cache.cached_stmts) == 3

    # Adding a 4th statement must evict SELECT 43 immediately, keeping cache size at exact limit
    {cache, stmt4} = S.prepare(cache, "SELECT 353")
    assert %Stmt{column_names: [:"353"], column_types: [nil]} = stmt4
    assert map_size(cache.cached_stmts) == 3
    assert map_size(cache.access) == 3
    assert Map.has_key?(cache.cached_stmts, "SELECT 42")
    assert Map.has_key?(cache.cached_stmts, "SELECT 44")
    assert Map.has_key?(cache.cached_stmts, "SELECT 353")
    refute Map.has_key?(cache.cached_stmts, "SELECT 43")

    # SELECT 42 is still cached; SELECT 43 must be re-prepared
    {cache, stmt1c} = S.prepare(cache, "SELECT 42", db_timeout: 5_000)
    assert stmt1a == stmt1c

    {_cache, stmt2b} = S.prepare(cache, "SELECT 43", db_timeout: 5_000)
    refute stmt2a == stmt2b
  end

  test "relays error in prepare" do
    {:ok, db} = Sqlitex.open(":memory:")
    on_exit(fn -> Sqlitex.close(db) end)
    cache = S.new(db, 3)

    assert {:error, {:sqlite_error, ~c'near "bogus": syntax error'}} =
             S.prepare(cache, "bogus", db_timeout: 5_000)
  end

  test "MRU repeat hit skips cache mutation and preserves exact LRU eviction order" do
    {:ok, db} = Sqlitex.open(":memory:")
    on_exit(fn -> Sqlitex.close(db) end)

    cache = S.new(db, 3)
    {cache, _} = S.prepare(cache, "SELECT 1")
    {cache, _} = S.prepare(cache, "SELECT 2")
    counter_before = cache.counter
    assert cache.last_sql == "SELECT 2"

    # Repeating the MRU statement must leave counter and cache struct unchanged
    {cache_hit, _} = S.prepare(cache, "SELECT 2")
    assert cache_hit.counter == counter_before
    assert cache_hit == cache

    # Cache is still below limit, yet touching SELECT 1 must update LRU order
    {cache, _} = S.prepare(cache, "SELECT 1")
    assert cache.counter == counter_before + 1
    assert cache.last_sql == "SELECT 1"

    {cache, _} = S.prepare(cache, "SELECT 3")
    # Adding a 4th statement must evict SELECT 2 (LRU), not SELECT 1
    {cache, _} = S.prepare(cache, "SELECT 4")
    assert map_size(cache.cached_stmts) == 3
    refute Map.has_key?(cache.cached_stmts, "SELECT 2")
    assert Map.has_key?(cache.cached_stmts, "SELECT 1")
    assert Map.has_key?(cache.cached_stmts, "SELECT 3")
    assert Map.has_key?(cache.cached_stmts, "SELECT 4")
  end

  test "limit 1 MRU repeat hit and eviction" do
    {:ok, db} = Sqlitex.open(":memory:")
    on_exit(fn -> Sqlitex.close(db) end)

    cache = S.new(db, 1)
    {cache, stmt1} = S.prepare(cache, "SELECT 10")
    {cache_hit, stmt1_hit} = S.prepare(cache, "SELECT 10")
    assert stmt1_hit == stmt1
    assert cache_hit == cache
    assert cache_hit.counter == 1

    {cache, _stmt2} = S.prepare(cache, "SELECT 20")
    assert map_size(cache.cached_stmts) == 1
    assert map_size(cache.access) == 1
    assert cache.last_sql == "SELECT 20"
    assert Map.has_key?(cache.cached_stmts, "SELECT 20")
    refute Map.has_key?(cache.cached_stmts, "SELECT 10")
  end
end
