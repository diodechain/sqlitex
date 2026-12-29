defmodule Sqlitex.ServerTest do
  use ExUnit.Case
  doctest Sqlitex.Server

  test "with_transaction commit" do
    alias Sqlitex.Server

    {:ok, server} = Server.start_link(~c":memory:")
    :ok = Server.exec(server, "create table foo(id integer)")

    Server.with_transaction(server, fn db ->
      :ok = Server.exec(db, "insert into foo (id) values (42)")
    end)

    assert Server.query(server, "select * from foo") == {:ok, [[{:id, 42}]]}
  end

  test "with_transaction rollback" do
    alias Sqlitex.Server

    {:ok, server} = Server.start_link(~c":memory:")
    :ok = Server.exec(server, "create table foo(id integer)")

    try do
      Server.with_transaction(server, fn db ->
        :ok = Server.exec(db, "insert into foo (id) values (42)")
        raise "Error to roll back transaction"
      end)
    rescue
      _ -> nil
    end

    assert Server.query(server, "select * from foo") == {:ok, []}
  end

  test "with_transaction rolls back and rethrows without crashing the server" do
    alias Sqlitex.Server

    {:ok, server} = Server.start_link(~c":memory:")
    on_exit(fn -> if Process.alive?(server), do: Server.stop(server) end)
    :ok = Server.exec(server, "create table foo(id integer)")

    thrown =
      catch_throw(
        Server.with_transaction(server, fn db ->
          :ok = Server.exec(db, "insert into foo (id) values (42)")
          throw(:custom_abort)
        end)
      )

    assert thrown == :custom_abort
    assert Process.alive?(server)
    assert Server.query(server, "select * from foo") == {:ok, []}

    # Subsequent transaction must succeed (rollback completed & :in_transaction cleared)
    assert {:ok, :ok} =
             Server.with_transaction(server, fn db ->
               Server.exec(db, "insert into foo (id) values (99)")
             end)

    assert Server.query(server, "select * from foo") == {:ok, [[{:id, 99}]]}
  end

  test "with_transaction preserves :esqlite3 timeout throw instead of wrapping in {:thrown, _}" do
    {:ok, db} = Sqlitex.open(~c":memory:")
    on_exit(fn -> Sqlitex.close(db) end)
    ref = make_ref()

    thrown =
      catch_throw(
        Sqlitex.with_transaction(db, fn _db ->
          throw({:error, :timeout, ref})
        end)
      )

    assert thrown == {:error, :timeout, ref}
  end

  test "with_transaction rolls back on exit and re-exits" do
    {:ok, db} = Sqlitex.open(~c":memory:")
    on_exit(fn -> Sqlitex.close(db) end)
    :ok = Sqlitex.exec(db, "create table foo(id integer)")

    exited =
      catch_exit(
        Sqlitex.with_transaction(db, fn conn ->
          :ok = Sqlitex.exec(conn, "insert into foo (id) values (1)")
          exit(:boom)
        end)
      )

    assert exited == :boom
    assert Sqlitex.query(db, "select * from foo") == {:ok, []}
    assert :esqlite3.get_autocommit(db) == true

    # Also verify Sqlitex.Server.with_transaction rolls back the DB on exit before stopping.
    path = Path.join(System.tmp_dir!(), "sqlitex_exit_#{System.unique_integer([:positive])}.sq3")
    {:ok, server} = GenServer.start(Sqlitex.Server, {path, 20, []})
    {:ok, reader} = Sqlitex.open(path)

    on_exit(fn ->
      if Process.alive?(server), do: Sqlitex.Server.stop(server)
      Sqlitex.close(reader)

      for suffix <- ["", "-wal", "-shm", "-journal"] do
        File.rm(path <> suffix)
      end
    end)

    :ok = Sqlitex.Server.exec(server, "create table foo(id integer)")

    server_exited =
      catch_exit(
        Sqlitex.Server.with_transaction(server, fn conn ->
          :ok = Sqlitex.Server.exec(conn, "insert into foo (id) values (2)")
          exit(:server_boom)
        end)
      )

    assert {:server_boom, _} = server_exited
    assert Sqlitex.query(reader, "select * from foo") == {:ok, []}
  end

  test "nested Server.with_transaction passes server pid and propagates throws" do
    alias Sqlitex.Server

    {:ok, server} = Server.start_link(~c":memory:")
    on_exit(fn -> if Process.alive?(server), do: Server.stop(server) end)
    :ok = Server.exec(server, "create table foo(id integer)")

    thrown =
      catch_throw(
        Server.with_transaction(server, fn outer_db ->
          assert outer_db == server
          :ok = Server.exec(outer_db, "insert into foo (id) values (1)")

          Server.with_transaction(outer_db, fn inner_db ->
            assert inner_db == server
            :ok = Server.exec(inner_db, "insert into foo (id) values (2)")
            throw(:nested_abort)
          end)
        end)
      )

    assert thrown == :nested_abort
    assert Process.alive?(server)
    assert Server.query(server, "select * from foo") == {:ok, []}

    assert {:ok, :ok} =
             Server.with_transaction(server, fn db ->
               Server.exec(db, "insert into foo (id) values (3)")
             end)

    assert Server.query(server, "select * from foo") == {:ok, [[{:id, 3}]]}
  end

  test "with_transaction ignores rollback error when SQLite auto-rolled back" do
    {:ok, db} = Sqlitex.open(~c":memory:")
    on_exit(fn -> Sqlitex.close(db) end)
    :ok = Sqlitex.exec(db, "create table foo(id integer)")

    result =
      Sqlitex.with_transaction(db, fn conn ->
        :ok = Sqlitex.exec(conn, "rollback")
        throw(:simulated_failure)
      end)

    assert result == {:thrown, :simulated_failure}
    assert :esqlite3.get_autocommit(db) == true
  end

  test "query returns {:error, {:busy, _}} instead of crashing on lock contention and retries cached statement" do
    alias Sqlitex.Server

    path = Path.join(System.tmp_dir!(), "sqlitex_busy_#{System.unique_integer([:positive])}.sq3")
    {:ok, writer} = Sqlitex.open(path)
    {:ok, server} = Server.start_link(path, db_timeout: 1_000)

    on_exit(fn ->
      if Process.alive?(server), do: Server.stop(server)
      Sqlitex.close(writer)

      for suffix <- ["", "-wal", "-shm", "-journal"] do
        File.rm(path <> suffix)
      end
    end)

    :ok = Sqlitex.exec(writer, "CREATE TABLE foo(id integer)")
    :ok = Sqlitex.exec(writer, "INSERT INTO foo (id) VALUES (1)")
    # Populate the server's prepared statement cache BEFORE acquiring the write lock
    # so the busy failure and retry exercise :esqlite3.reset/1 on a cached statement.
    assert {:ok, _} = Server.prepare(server, "INSERT INTO foo (id) VALUES (3)")
    :ok = Sqlitex.exec(writer, "BEGIN IMMEDIATE")
    :ok = Sqlitex.exec(writer, "INSERT INTO foo (id) VALUES (2)")

    :ok = Server.exec(server, "PRAGMA busy_timeout = 0")

    # First attempt hits SQLITE_BUSY on the cached prepared statement
    result = Server.query(server, "INSERT INTO foo (id) VALUES (3)")
    assert {:error, {:busy, _}} = result
    assert Process.alive?(server)

    tx_result =
      Server.with_transaction(server, fn db ->
        Server.query(db, "INSERT INTO foo (id) VALUES (4)")
      end)

    assert {:ok, {:error, {:busy, _}}} = tx_result
    assert Process.alive?(server)

    :ok = Sqlitex.exec(writer, "ROLLBACK")

    # Retry the exact same cached prepared statement after lock release
    assert {:ok, []} = Server.query(server, "INSERT INTO foo (id) VALUES (3)")

    assert Server.query(server, "select id from foo order by id") ==
             {:ok, [[{:id, 1}], [{:id, 3}]]}
  end

  test "init preserves statements cached during init callback and cleans process dict on error" do
    alias Sqlitex.Server

    {:ok, server} =
      Server.start_link(~c":memory:",
        init: fn pid ->
          :ok = Server.exec(pid, "CREATE TABLE t (id INTEGER PRIMARY KEY)")
          {:ok, _} = Server.prepare(pid, "SELECT id FROM t WHERE id = ?1")
        end
      )

    on_exit(fn -> if Process.alive?(server), do: Server.stop(server) end)

    {_db, cache, _config} = :sys.get_state(server)
    assert Map.has_key?(cache.cached_stmts, "SELECT id FROM t WHERE id = ?1")
    {:dictionary, dict} = Process.info(server, :dictionary)
    refute List.keymember?(dict, {:state, server}, 0)

    Process.flag(:trap_exit, true)

    assert {:error, {%RuntimeError{message: "init fail"}, _}} =
             Server.start_link(~c":memory:",
               init: fn _pid -> raise "init fail" end
             )
  end

  test "query_async handles batches, invalid SQL, and SELECT without corrupting state" do
    alias Sqlitex.Server

    {:ok, server} = Server.start_link(~c":memory:", db_timeout: 1_000)
    on_exit(fn -> if Process.alive?(server), do: Server.stop(server) end)

    :ok = Server.exec(server, "CREATE TABLE q (id INTEGER PRIMARY KEY, val TEXT)")

    # Send a batch including a valid insert, a bad SQL query, and a SELECT
    Server.query_async(server, "INSERT INTO q VALUES (1, 'a')")
    Server.query_async(server, "INSERT INTO bogus_table VALUES (99)")
    Server.query_async(server, "SELECT val FROM q WHERE id = 1")
    Server.query_async(server, "INSERT INTO q VALUES (2, 'b')")

    # Synchronous barrier guarantees async messages have drained
    assert {:ok, [[id: 1, val: "a"], [id: 2, val: "b"]]} =
             Server.query(server, "SELECT id, val FROM q ORDER BY id")

    # Statement cache must not contain BEGIN/COMMIT transaction control statements
    {_db, cache, _config} = :sys.get_state(server)
    refute Map.has_key?(cache.cached_stmts, "BEGIN TRANSACTION")
    refute Map.has_key?(cache.cached_stmts, "COMMIT TRANSACTION")

    # Server must still accept normal transactions cleanly
    assert {:ok, :ok} =
             Server.with_transaction(server, fn db ->
               Server.exec(db, "INSERT INTO q VALUES (3, 'c')")
             end)
  end

  test "exec, prepare, and with_transaction forward per-call opts and legacy tuples still work" do
    alias Sqlitex.Server

    {:ok, server} = Server.start_link(~c":memory:")
    on_exit(fn -> if Process.alive?(server), do: Server.stop(server) end)

    assert :ok = Server.exec(server, "CREATE TABLE opts_t (id INTEGER)", db_timeout: 2_000)

    assert {:ok, %{columns: [:id]}} =
             Server.prepare(server, "SELECT id FROM opts_t", db_timeout: 2_000)

    assert {:ok, :ok} =
             Server.with_transaction(
               server,
               fn db -> Server.exec(db, "INSERT INTO opts_t VALUES (1)") end,
               db_timeout: 2_000
             )

    # Backwards-compatible legacy direct GenServer.call tuples
    assert :ok = GenServer.call(server, {:exec, "INSERT INTO opts_t VALUES (2)"})
    assert {:ok, %{columns: [:id]}} = GenServer.call(server, {:prepare, "SELECT id FROM opts_t"})
    assert {:ok, [[id: 1], [id: 2]]} = Server.query(server, "SELECT id FROM opts_t ORDER BY id")
  end

  test "Config lazy lookup respects caller opts, explicit nil, :timeout fallback, and app env" do
    alias Sqlitex.Config

    prev_call = Application.get_env(:sqlitex, :call_timeout)
    prev_db = Application.get_env(:sqlitex, :db_timeout)
    prev_chunk = Application.get_env(:sqlitex, :db_chunk_size)

    on_exit(fn ->
      for {k, v} <- [call_timeout: prev_call, db_timeout: prev_db, db_chunk_size: prev_chunk] do
        if is_nil(v),
          do: Application.delete_env(:sqlitex, k),
          else: Application.put_env(:sqlitex, k, v)
      end
    end)

    Application.put_env(:sqlitex, :call_timeout, 111)
    Application.put_env(:sqlitex, :db_timeout, 222)
    Application.put_env(:sqlitex, :db_chunk_size, 333)

    assert Config.call_timeout([]) == 111
    assert Config.call_timeout(call_timeout: 10, timeout: 20) == 10
    assert Config.call_timeout(timeout: 20) == 20
    assert Config.call_timeout(call_timeout: nil, timeout: 20) == nil
    assert Config.call_timeout(timeout: nil) == nil

    assert Config.db_timeout([]) == 222
    assert Config.db_timeout(db_timeout: 50, db_timeout: 999) == 50
    assert Config.db_timeout(db_timeout: nil) == nil

    assert Config.db_chunk_size([]) == 333
    assert Config.db_chunk_size(db_chunk_size: 40, db_chunk_size: 999) == 40
    assert Config.db_chunk_size(db_chunk_size: nil) == nil
  end

  test "per-call db_timeout overrides server default and repeated queries in transaction preserve cache" do
    alias Sqlitex.Server

    {:ok, server} = Server.start_link(~c":memory:", db_timeout: 1)
    on_exit(fn -> if Process.alive?(server), do: Server.stop(server) end)

    # Caller opts prepended ahead of server config must win in :lists.keyfind/3
    assert :ok =
             Server.exec(server, "CREATE TABLE tx_cache (id INTEGER PRIMARY KEY)",
               db_timeout: 5_000
             )

    assert {:ok, :ok} =
             Server.with_transaction(
               server,
               fn conn ->
                 for id <- 1..5 do
                   assert {:ok, []} =
                            Server.query(conn, "INSERT INTO tx_cache VALUES (?1)",
                              bind: [id],
                              db_timeout: 5_000
                            )
                 end

                 :ok
               end,
               db_timeout: 5_000
             )

    {_db, cache, _config} = :sys.get_state(server)
    assert cache.last_sql == "INSERT INTO tx_cache VALUES (?1)"
    assert cache.counter == 1

    assert {:ok, [[cnt: 5]]} =
             Server.query(server, "SELECT COUNT(*) AS cnt FROM tx_cache", db_timeout: 5_000)

    # Also ensure query_rows prepends {:into, :raw_list} ahead of caller :into opt
    assert {:ok, %{rows: [[5]], columns: [:cnt]}} =
             Server.query_rows(server, "SELECT COUNT(*) AS cnt FROM tx_cache",
               into: %{},
               db_timeout: 5_000
             )
  end
end
