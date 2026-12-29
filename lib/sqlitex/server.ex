defmodule Sqlitex.Server do
  @moduledoc """
  Sqlitex.Server provides a GenServer to wrap a sqlitedb.
  This makes it easy to share a SQLite database between multiple processes without worrying about concurrency issues.
  You can also register the process with a name so you can query by name later.

  ## Unsupervised Example
  ```
  iex> {:ok, pid} = Sqlitex.Server.start_link(":memory:", [name: :example])
  iex> Sqlitex.Server.exec(pid, "CREATE TABLE t (a INTEGER, b INTEGER)")
  :ok
  iex> Sqlitex.Server.exec(pid, "INSERT INTO t (a, b) VALUES (1, 1), (2, 2), (3, 3)")
  :ok
  iex> Sqlitex.Server.query(pid, "SELECT * FROM t WHERE b = 2")
  {:ok, [[a: 2, b: 2]]}
  iex> Sqlitex.Server.query(:example, "SELECT * FROM t ORDER BY a LIMIT 1", into: %{})
  {:ok, [%{a: 1, b: 1}]}
  iex> Sqlitex.Server.query_rows(:example, "SELECT * FROM t ORDER BY a LIMIT 2")
  {:ok, %{rows: [[1, 1], [2, 2]], columns: [:a, :b], types: [:integer, :integer], changes: 3}}
  iex> Sqlitex.Server.prepare(:example, "SELECT * FROM t")
  {:ok, %{columns: [:a, :b], types: [:integer, :integer]}}
    # Subsequent queries using this exact statement will now operate more efficiently
    # because this statement has been cached.
  iex> Sqlitex.Server.prepare(:example, "INVALID SQL")
  {:error, {:sqlite_error, ~c'near "INVALID": syntax error'}}
  iex> Sqlitex.Server.stop(:example)
  :ok
  iex> :timer.sleep(10) # wait for the process to exit asynchronously
  iex> Process.alive?(pid)
  false

  ```

  ## Supervised Example
  ```
  import Supervisor.Spec

  children = [
    worker(Sqlitex.Server, ["priv/my_db.sqlite3", [name: :my_db])
  ]

  Supervisor.start_link(children, strategy: :one_for_one)
  ```
  """

  use GenServer

  alias Sqlitex.Config
  alias Sqlitex.Server.StatementCache, as: Cache
  alias Sqlitex.Statement
  require Logger

  @doc """
  Starts a SQLite Server (GenServer) instance.

  In addition to the options that are typically provided to `GenServer.start_link/3`,
  you can also specify:

  - `stmt_cache_size: (positive_integer)` to override the default limit (20) of statements
    that are cached when calling `prepare/3`.
  - `db_timeout: (positive_integer)` to override `:esqlite3`'s default timeout of 5000 ms for
    interactions with the database. This can also be set in `config.exs` as `config :sqlitex, db_timeout: 5_000`.
  - `db_chunk_size: (positive_integer)` to override `:esqlite3`'s default chunk_size of 5000 rows
    to read from native sqlite and send to erlang process in one bulk.
    This can also be set in `config.exs` as `config :sqlitex, db_chunk_size: 5_000`.
  """
  def start_link(db_path, opts \\ []) do
    {stmt_cache_size, opts} = Keyword.pop(opts, :stmt_cache_size, 20)
    {db_timeout, opts} = Keyword.pop(opts, :db_timeout)
    {db_chunk_size, opts} = Keyword.pop(opts, :db_chunk_size)
    {init, opts} = Keyword.pop(opts, :init)

    config = [
      db_timeout: db_timeout || Config.db_timeout(opts),
      db_chunk_size: db_chunk_size || Config.db_chunk_size(opts)
    ]

    GenServer.start_link(__MODULE__, {db_path, stmt_cache_size, config, init}, opts)
  end

  ## GenServer callbacks

  def init({db_path, stmt_cache_size, config}) do
    {init, config} = Keyword.pop(config, :init)
    init({db_path, stmt_cache_size, config, init})
  end

  def init({db_path, stmt_cache_size, config, init})
      when is_integer(stmt_cache_size) and stmt_cache_size > 0 do
    case Sqlitex.open(db_path, config) do
      {:ok, db} ->
        state = {db, Cache.new(db, stmt_cache_size), config}

        state =
          if init != nil do
            Process.put({:state, self()}, state)

            try do
              init.(self())
              Process.get({:state, self()})
            after
              Process.delete({:state, self()})
            end
          else
            state
          end

        {:ok, state}

      {:error, reason} ->
        {:stop, reason}
    end
  end

  def handle_call({:exec, sql}, from, state) do
    handle_call({:exec, sql, []}, from, state)
  end

  def handle_call({:exec, sql, opts}, _from, {db, stmt_cache, config}) do
    result = Sqlitex.exec(db, sql, merge_opts(config, opts))
    {:reply, result, {db, stmt_cache, config}}
  end

  def handle_call({:query, sql, opts}, _from, {db, stmt_cache, config} = state) do
    case query_impl(sql, stmt_cache, merge_opts(config, opts)) do
      {:ok, result, new_cache} when new_cache.counter == stmt_cache.counter ->
        {:reply, {:ok, result}, state}

      {:ok, result, new_cache} ->
        {:reply, {:ok, result}, {db, new_cache, config}}

      err ->
        {:reply, err, state}
    end
  end

  def handle_call({:query_rows, sql, opts}, _from, {db, stmt_cache, config} = state) do
    case query_rows_impl(sql, stmt_cache, merge_opts(config, opts)) do
      {:ok, result, new_cache} when new_cache.counter == stmt_cache.counter ->
        {:reply, {:ok, result}, state}

      {:ok, result, new_cache} ->
        {:reply, {:ok, result}, {db, new_cache, config}}

      err ->
        {:reply, err, state}
    end
  end

  def handle_call({:prepare, sql}, from, state) do
    handle_call({:prepare, sql, []}, from, state)
  end

  def handle_call({:prepare, sql, opts}, _from, {db, stmt_cache, config} = state) do
    case prepare_impl(sql, stmt_cache, merge_opts(config, opts)) do
      {:ok, result, new_cache} when new_cache.counter == stmt_cache.counter ->
        {:reply, {:ok, result}, state}

      {:ok, result, new_cache} ->
        {:reply, {:ok, result}, {db, new_cache, config}}

      err ->
        {:reply, err, state}
    end
  end

  def handle_call({:create_table, name, table_opts, cols}, _from, {db, stmt_cache, config}) do
    result = Sqlitex.create_table(db, name, table_opts, cols, config)
    {:reply, result, {db, stmt_cache, config}}
  end

  def handle_call({:set_update_hook, pid, opts}, _from, {db, stmt_cache, config}) do
    result = Sqlitex.set_update_hook(db, pid, merge_opts(config, opts))
    {:reply, result, {db, stmt_cache, config}}
  end

  def handle_call({:with_transaction, fun}, from, state) do
    handle_call({:with_transaction, fun, []}, from, state)
  end

  def handle_call({:with_transaction, fun, opts}, _from, {db, _stmt_cache, config} = state) do
    Process.put({:state, self()}, state)

    try do
      result = do_with_transaction(db, fun, merge_opts(config, opts))
      {:reply, result, Process.get({:state, self()})}
    after
      Process.delete({:state, self()})
    end
  end

  def handle_info({:query, sql, opts}, {db, _stmt_cache, config} = state) do
    queries = collect(100, [{sql, opts}])

    state =
      case queries do
        [{single_sql, single_opts}] ->
          async_query_impl(state, single_sql, merge_opts(config, single_opts))

        _multiple ->
          ordered = Enum.reverse(queries)

          case Sqlitex.with_transaction(
                 db,
                 fn _db ->
                   Enum.reduce(ordered, state, fn {q_sql, q_opts}, acc_state ->
                     async_query_impl(acc_state, q_sql, merge_opts(config, q_opts))
                   end)
                 end,
                 config
               ) do
            {:ok, new_state} ->
              new_state

            err ->
              Logger.warning("Async SQL batch transaction failed: #{inspect(err)}")
              state
          end
      end

    {:noreply, state}
  end

  def handle_cast(:stop, {db, stmt_cache, config}) do
    {:stop, :normal, {db, stmt_cache, config}}
  end

  def terminate(_reason, {db, _stmt_cache, config}) do
    Sqlitex.close(db, config)
    :ok
  end

  ## Public API

  @doc """
  Same as `Sqlitex.exec/3` but using the shared db connections saved in the GenServer state.

  Returns the results otherwise.
  """
  def exec(pid, sql, opts \\ []) do
    call(pid, {:exec, sql, opts}, opts)
  end

  @doc """
  Same as `Sqlitex.Query.query/3` but using the shared db connections saved in the GenServer state.

  Returns the results otherwise.
  """
  def query(pid, sql, opts \\ []) do
    call(pid, {:query, sql, opts}, opts)
  end

  @doc """
  Same as `Sqlitex.Query.query/3` but using the shared db connections saved in the GenServer state and
  executing async.

  Returns the results otherwise.
  """
  def query_async(pid, sql, opts \\ []) do
    send(pid, {:query, sql, opts})
  end

  @doc """
  Same as `Sqlitex.Query.query_rows/3` but using the shared db connections saved in the GenServer state.

  Returns the results otherwise.
  """
  def query_rows(pid, sql, opts \\ []) do
    call(pid, {:query_rows, sql, opts}, opts)
  end

  def set_update_hook(server_pid, notification_pid, opts \\ []) do
    call(server_pid, {:set_update_hook, notification_pid, opts}, opts)
  end

  @doc """
  Prepares a SQL statement for future use.

  This causes a call to [`sqlite3_prepare_v2`](https://sqlite.org/c3ref/prepare.html)
  to be executed in the Server process. To protect the reference to the corresponding
  [`sqlite3_stmt` struct](https://sqlite.org/c3ref/stmt.html) from misuse in other
  processes, that reference is not passed back. Instead, prepared statements are
  cached in the Server process. If a subsequent call to `query/3` or `query_rows/3`
  is made with a matching SQL statement, the prepared statement is reused.

  Prepared statements are purged from the cache when the cache exceeds the configured
  limit (20 statements by default).

  Returns summary information about the prepared statement.
  `{:ok, %{columns: [:column1_name, :column2_name,... ], types: [:column1_type, ...]}}`
  on success or `{:error, {:reason_code, ~c'SQLite message'}}` if the statement
  could not be prepared.
  """
  def prepare(pid, sql, opts \\ []) do
    call(pid, {:prepare, sql, opts}, opts)
  end

  def create_table(pid, name, table_opts \\ [], cols) do
    call(pid, {:create_table, name, table_opts, cols}, [])
  end

  def stop(pid) do
    GenServer.cast(pid, :stop)
  end

  @doc """
    Runs `fun` inside a transaction. If `fun` returns without raising an exception,
    throwing, or exiting, the transaction will be committed via `commit`. Otherwise,
    `rollback` will be called and the exception/throw/exit is propagated to the caller.

    Be careful if `fun` might take a long time to run. The function is executed in the
    context of the server and therefore blocks other requests until it's finished.

    Note: Direct `GenServer.call(pid, {:with_transaction, fun})` callers must handle
    `{:thrown, value}` replies (for example by calling `throw(value)`), since throws
    inside `fun` are returned to the caller instead of crashing the server.

    ## Examples
      iex> {:ok, server} = Sqlitex.Server.start_link(":memory:")
      iex> Sqlitex.Server.with_transaction(server, fn(db) ->
      ...>   Sqlitex.Server.exec(db, "create table foo(id integer)")
      ...>   Sqlitex.Server.exec(db, "insert into foo (id) values(42)")
      ...> end)
      iex> Sqlitex.Server.query(server, "select * from foo")
      {:ok, [[{:id, 42}]]}
  """
  def with_transaction(pid, fun, opts \\ []) do
    case call(pid, {:with_transaction, fun, opts}, opts) do
      {:rescued, error, trace} ->
        Kernel.reraise(error, trace)

      {:thrown, value} ->
        throw(value)

      other ->
        other
    end
  end

  ## Helpers
  defp merge_opts(config, []), do: config
  defp merge_opts(config, [opt]), do: [opt | config]
  defp merge_opts(config, [opt1, opt2]), do: [opt1, opt2 | config]
  defp merge_opts(config, opts), do: opts ++ config

  defp bind_opt(opts) do
    case :lists.keyfind(:bind, 1, opts) do
      {:bind, val} -> val
      false -> []
    end
  end

  defp call(nil, _command, _opts) do
    throw(:no_such_process)
  end

  defp call(atom, command, opts) when is_atom(atom) do
    call(Process.whereis(atom), command, opts)
  end

  defp call(pid, command, opts) when is_pid(pid) do
    if pid == self() do
      key = {:state, pid}
      state = Process.get(key)

      case command do
        {:with_transaction, fun, tx_opts} ->
          {db, _stmt_cache, config} = state

          case do_with_transaction(db, fun, merge_opts(config, tx_opts)) do
            {:rescued, error, trace} -> Kernel.reraise(error, trace)
            {:thrown, value} -> throw(value)
            other -> other
          end

        _other ->
          {:reply, result, new_state} = handle_call(command, nil, state)

          if elem(new_state, 1).counter != elem(state, 1).counter do
            Process.put(key, new_state)
          end

          result
      end
    else
      GenServer.call(pid, command, Config.call_timeout(opts))
    end
  end

  defp do_with_transaction(db, fun, config) do
    pid = self()

    if Process.get({:in_transaction, pid}) do
      {:ok, fun.(pid)}
    else
      Process.put({:in_transaction, pid}, true)

      try do
        Sqlitex.with_transaction(db, fn _db -> fun.(pid) end, config)
      after
        Process.delete({:in_transaction, pid})
      end
    end
  end

  def collect(0, ret) do
    ret
  end

  def collect(n, ret) do
    receive do
      {:query, sql, opt} -> collect(n - 1, [{sql, opt} | ret])
    after
      0 ->
        ret
    end
  end

  defp async_query_impl({db, stmt_cache, config} = state, sql, opts) do
    case Cache.prepare(stmt_cache, sql, opts) do
      {%Cache{} = new_cache, stmt} ->
        case Statement.bind_values(stmt, bind_opt(opts), opts) do
          {:ok, stmt} ->
            case Statement.exec(stmt, opts) do
              :ok ->
                {db, new_cache, config}

              {:row, _row} ->
                _ = :esqlite3.reset(stmt.statement)
                {db, new_cache, config}

              err ->
                Logger.warning("Async SQL exec failed for #{sql}: #{inspect(err)}")
                {db, new_cache, config}
            end

          err ->
            Logger.warning("Async SQL bind failed for #{sql}: #{inspect(err)}")
            {db, new_cache, config}
        end

      err ->
        Logger.warning("Async SQL prepare failed for #{sql}: #{inspect(err)}")
        state
    end
  end

  def warn_threshold(ms) when is_integer(ms) do
    :persistent_term.put(:sqlitex_warn_threshold, ms)
  end

  def warn_threshold() do
    :persistent_term.get(:sqlitex_warn_threshold, 200_000)
  end

  defp finish_query(sql, t0, ret) do
    time = :erlang.monotonic_time(:microsecond) - t0

    if time > warn_threshold() do
      Logger.warning("SLOW Sql: #{sql} took #{div(time, 10_000) / 100}s")
    end

    :telemetry.execute(
      [:sqlitex, :query, :done],
      %{latency: time},
      %{sql: sql}
    )

    ret
  end

  defp query_impl(sql, stmt_cache, opts) do
    t0 = :erlang.monotonic_time(:microsecond)

    ret =
      with {%Cache{} = new_cache, stmt} <- Cache.prepare(stmt_cache, sql, opts),
           {:ok, stmt} <- Statement.bind_values(stmt, bind_opt(opts), opts),
           {:ok, rows} <- Statement.fetch_all(stmt, opts),
           do: {:ok, rows, new_cache}

    finish_query(sql, t0, ret)
  end

  defp query_rows_impl(sql, stmt_cache, opts) do
    t0 = :erlang.monotonic_time(:microsecond)

    ret =
      with {%Cache{} = new_cache, stmt} <- Cache.prepare(stmt_cache, sql, opts),
           {:ok, stmt} <- Statement.bind_values(stmt, bind_opt(opts), opts),
           {:ok, rows} <- Statement.fetch_all(stmt, [{:into, :raw_list} | opts]),
           {:ok, changes} <- Sqlitex.changes(stmt.database),
           do:
             {:ok,
              %{
                rows: rows,
                columns: stmt.column_names,
                types: stmt.column_types,
                changes: changes
              }, new_cache}

    finish_query(sql, t0, ret)
  end

  defp prepare_impl(sql, stmt_cache, opts) do
    with {%Cache{} = new_cache, stmt} <- Cache.prepare(stmt_cache, sql, opts),
         do: {:ok, %{columns: stmt.column_names, types: stmt.column_types}, new_cache}
  end
end
