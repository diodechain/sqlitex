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
end
