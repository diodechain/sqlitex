defmodule Sqlitex.StatementTest do
  use ExUnit.Case, async: true
  doctest Sqlitex.Statement

  test "fetch_all! works" do
    {:ok, db} = Sqlitex.open(":memory:")

    result =
      db
      |> Sqlitex.Statement.prepare!("PRAGMA user_version;")
      |> Sqlitex.Statement.fetch_all!(db_timeout: 1_000)

    assert result == [[user_version: 0]]
  end

  test "fetch_all! works with db_chunk_size" do
    {:ok, db} = Sqlitex.open(":memory:")

    result =
      db
      |> Sqlitex.Statement.prepare!("PRAGMA user_version;")
      |> Sqlitex.Statement.fetch_all!(db_timeout: 1_000, db_chunk_size: 1_000)

    assert result == [[user_version: 0]]
  end

  test "RETURNING pseudo-syntax returns id from a single row insert" do
    {:ok, db} = Sqlitex.open(":memory:")

    Sqlitex.exec(db, "CREATE TABLE x(id INTEGER PRIMARY KEY AUTOINCREMENT, str)")

    stmt =
      Sqlitex.Statement.prepare!(
        db,
        "INSERT INTO x(str) VALUES (?1) " <>
          ";--RETURNING ON INSERT x,id"
      )

    rows = Sqlitex.Statement.fetch_all!(stmt, db_timeout: 1_000)
    assert rows == [[id: 1]]
  end

  test "RETURNING pseudo-syntax returns id from a single row insert as a raw list" do
    {:ok, db} = Sqlitex.open(":memory:")

    Sqlitex.exec(db, "CREATE TABLE x(id INTEGER PRIMARY KEY AUTOINCREMENT, str)")

    stmt =
      Sqlitex.Statement.prepare!(
        db,
        "INSERT INTO x(str) VALUES (?1) " <>
          ";--RETURNING ON INSERT x,id"
      )

    rows = Sqlitex.Statement.fetch_all!(stmt, into: :raw_list)
    assert rows == [[1]]
  end

  test "RETURNING pseudo-syntax returns id from a multi-row insert" do
    {:ok, db} = Sqlitex.open(":memory:")

    Sqlitex.exec(db, "CREATE TABLE x(id INTEGER PRIMARY KEY AUTOINCREMENT, str)")

    stmt =
      Sqlitex.Statement.prepare!(
        db,
        "INSERT INTO x(str) VALUES ('x'),('y'),('z') " <>
          ";--RETURNING ON INSERT x,id"
      )

    rows = Sqlitex.Statement.fetch_all!(stmt, db_timeout: 1_000)
    assert rows == [[id: 1], [id: 2], [id: 3]]
  end

  test "RETURNING pseudo-syntax returns id from a multi-row insert as a raw list" do
    {:ok, db} = Sqlitex.open(":memory:")

    Sqlitex.exec(db, "CREATE TABLE x(id INTEGER PRIMARY KEY AUTOINCREMENT, str)")

    stmt =
      Sqlitex.Statement.prepare!(
        db,
        "INSERT INTO x(str) VALUES ('x'),('y'),('z') " <>
          ";--RETURNING ON INSERT x,id"
      )

    rows = Sqlitex.Statement.fetch_all!(stmt, db_timeout: 1_000, into: :raw_list)
    assert rows == [[1], [2], [3]]
  end

  test "RETURNING pseudo-syntax doesn't mask error when query fails" do
    {:ok, db} = Sqlitex.open(":memory:")

    Sqlitex.exec(db, "CREATE TABLE x(id INTEGER PRIMARY KEY AUTOINCREMENT, str)")
    Sqlitex.exec(db, "CREATE UNIQUE INDEX x_str ON x(str)")

    Sqlitex.exec(db, "INSERT INTO x(str) VALUES ('x'),('y'),('z')")

    stmt =
      Sqlitex.Statement.prepare!(
        db,
        "INSERT INTO x(str) VALUES ('x') " <>
          ";--RETURNING ON INSERT x,id"
      )

    result = Sqlitex.Statement.fetch_all(stmt, db_timeout: 1_000, into: :raw_list)
    assert result == {:error, {:constraint, ~c"UNIQUE constraint failed: x.str"}}
  end

  test "custom query timeouts are passed through to esqlite" do
    {:ok, db} = Sqlitex.open(":memory:")

    {:error, reason, _} =
      catch_throw(
        db
        |> Sqlitex.Statement.prepare!("""
          WITH RECURSIVE r(i) AS (
            VALUES(0)
            UNION ALL
            SELECT i FROM r
            LIMIT 1000000
          )
          SELECT i FROM r WHERE i = 1
        """)
        |> Sqlitex.Statement.fetch_all!(db_timeout: 1)
      )

    assert reason == :timeout
  end

  test "prepare! raise" do
    {:ok, db} = Sqlitex.open(":memory:")

    assert_raise Sqlitex.Statement.PrepareError, fn ->
      Sqlitex.Statement.prepare!(db, "SELECT * FROMMMM TABLE;")
    end
  end

  test "build_values error" do
    {:ok, db} = Sqlitex.open(":memory:")

    :ok = Sqlitex.exec(db, "CREATE TABLE bv (id INTEGER PRIMARY KEY);")

    result =
      db
      |> Sqlitex.Statement.prepare!("SELECT * FROM bv")
      |> Sqlitex.Statement.bind_values([1])

    assert result == {:error, :args_wrong_length}
  end

  test "build_values! ok" do
    {:ok, db} = Sqlitex.open(":memory:")

    :ok = Sqlitex.exec(db, "CREATE TABLE bv (id INTEGER PRIMARY KEY);")

    assert {:ok, _stmt} =
             db
             |> Sqlitex.Statement.prepare!("SELECT * FROM bv WHERE id = ?1")
             |> Sqlitex.Statement.bind_values([1])
  end

  test "build_values! raise" do
    {:ok, db} = Sqlitex.open(":memory:")

    :ok = Sqlitex.exec(db, "CREATE TABLE bv (id INTEGER PRIMARY KEY);")

    assert_raise Sqlitex.Statement.BindValuesError, fn ->
      db
      |> Sqlitex.Statement.prepare!("SELECT * FROM bv")
      |> Sqlitex.Statement.bind_values!([1])
    end
  end

  test "fetch_all! raise" do
    {:ok, db} = Sqlitex.open(":memory:")

    :ok = Sqlitex.exec(db, "CREATE TABLE bv (id INTEGER PRIMARY KEY);")
    :ok = Sqlitex.exec(db, "BEGIN TRANSACTION;")

    assert_raise Sqlitex.Statement.FetchAllError, fn ->
      db
      |> Sqlitex.Statement.prepare!("BEGIN TRANSACTION;")
      |> Sqlitex.Statement.fetch_all!(db_timeout: 1_000)
    end
  end

  test "exec! raise" do
    {:ok, db} = Sqlitex.open(":memory:")

    :ok = Sqlitex.exec(db, "CREATE TABLE bv (id INTEGER PRIMARY KEY);")
    :ok = Sqlitex.exec(db, "BEGIN TRANSACTION;")

    assert_raise Sqlitex.Statement.ExecError, fn ->
      db
      |> Sqlitex.Statement.prepare!("BEGIN TRANSACTION;")
      |> Sqlitex.Statement.exec!(db_timeout: 1_000)
    end
  end

  test "fetch_all!/1 works with default opts" do
    {:ok, db} = Sqlitex.open(":memory:")
    on_exit(fn -> Sqlitex.close(db) end)

    result =
      db
      |> Sqlitex.Statement.prepare!("PRAGMA user_version;")
      |> Sqlitex.Statement.fetch_all!()

    assert result == [[user_version: 0]]
  end

  test "exec/2 resets statement on error so it can be reused" do
    {:ok, db} = Sqlitex.open(":memory:")
    on_exit(fn -> Sqlitex.close(db) end)

    :ok = Sqlitex.exec(db, "CREATE TABLE uniq_t (id INTEGER PRIMARY KEY)")
    stmt = Sqlitex.Statement.prepare!(db, "INSERT INTO uniq_t VALUES (?1)")

    assert {:ok, _} = Sqlitex.Statement.bind_values(stmt, [1])
    assert :ok = Sqlitex.Statement.exec(stmt)

    # Duplicate key triggers constraint error; statement must be reset and reusable
    assert {:ok, _} = Sqlitex.Statement.bind_values(stmt, [1])
    assert {:error, {:constraint, _}} = Sqlitex.Statement.exec(stmt)

    assert {:ok, _} = Sqlitex.Statement.bind_values(stmt, [2])
    assert :ok = Sqlitex.Statement.exec(stmt)
    assert Sqlitex.query!(db, "SELECT id FROM uniq_t ORDER BY id") == [[id: 1], [id: 2]]
  end

  test "time_to_string pads cleanly even when digits exceed target width" do
    assert Sqlitex.Statement.time_to_string({1, 2, 3, 45}) == "01:02:03.000045"
    assert Sqlitex.Statement.time_to_string({1, 2, 3, 1_234_567}) == "01:02:03.1234567"
  end

  test "multiple RETURNING queries generate unique SQL identifiers cleanly" do
    {:ok, db} = Sqlitex.open(":memory:")
    on_exit(fn -> Sqlitex.close(db) end)

    :ok = Sqlitex.exec(db, "CREATE TABLE rx(id INTEGER PRIMARY KEY AUTOINCREMENT, v TEXT)")

    stmt =
      Sqlitex.Statement.prepare!(db, "INSERT INTO rx(v) VALUES (?1) ;--RETURNING ON INSERT rx,id")

    ids =
      for i <- 1..20 do
        {:ok, stmt} = Sqlitex.Statement.bind_values(stmt, ["v#{i}"])
        [[id: id]] = Sqlitex.Statement.fetch_all!(stmt, db_timeout: 1_000)
        id
      end

    assert ids == Enum.to_list(1..20)
  end
end
