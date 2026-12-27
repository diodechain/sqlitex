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
  end

  test "query returns {:error, {:busy, _}} instead of crashing on lock contention" do
    alias Sqlitex.Server

    path = Path.join(System.tmp_dir!(), "sqlitex_busy_#{System.unique_integer([:positive])}.sq3")

    try do
      {:ok, writer} = Sqlitex.open(path)
      :ok = Sqlitex.exec(writer, "CREATE TABLE foo(id integer)")
      :ok = Sqlitex.exec(writer, "INSERT INTO foo (id) VALUES (1)")
      :ok = Sqlitex.exec(writer, "BEGIN IMMEDIATE")
      :ok = Sqlitex.exec(writer, "INSERT INTO foo (id) VALUES (2)")

      {:ok, server} = Server.start_link(path, db_timeout: 1_000)
      :ok = Server.exec(server, "PRAGMA busy_timeout = 0")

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
      Sqlitex.close(writer)
      assert Server.query(server, "select id from foo") == {:ok, [[{:id, 1}]]}
    after
      File.rm(path)
    end
  end
end
