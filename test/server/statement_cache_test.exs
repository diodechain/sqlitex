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
end
