defmodule Sqlitex.Server.StatementCache do
  @moduledoc """
  Implements a least-recently used (LRU) cache for prepared SQLite statements.

  Caches a fixed number of prepared statements and purges the least-recently used
  statement when that limit would be exceeded.
  """

  defstruct db: false, limit: 1, cached_stmts: %{}, access: %{}, counter: 0, last_sql: nil

  @doc """
  Creates a new prepared statement cache.
  """
  def new(db, limit) when is_integer(limit) and limit > 0 do
    %__MODULE__{db: db, limit: limit}
  end

  @doc """
  Given a statement cache and an SQL statement (string), returns a tuple containing
  the updated statement cache and a prepared SQL statement.

  If possible, reuses an existing prepared statement. If not, prepares the statement
  and adds it to the cache, evicting the least-recently used prepared statement if
  the cache is already at its configured limit.

  Will return `{:error, reason}` if SQLite is unable to prepare the statement.
  """
  def prepare(
        %__MODULE__{cached_stmts: cached_stmts, last_sql: last_sql} = cache,
        sql,
        opts \\ []
      )
      when is_binary(sql) and byte_size(sql) > 0 do
    case cached_stmts do
      %{^sql => stmt} when sql == last_sql -> {cache, stmt}
      %{^sql => stmt} -> {touch(cache, sql), stmt}
      _ -> prepare_new_statement(cache, sql, opts)
    end
  end

  defp prepare_new_statement(%__MODULE__{db: db} = cache, sql, opts) do
    case Sqlitex.Statement.prepare(db, sql, opts) do
      {:ok, prepared} ->
        {store_new_stmt(cache, sql, prepared), prepared}

      error ->
        error
    end
  end

  defp store_new_stmt(
         %__MODULE__{
           limit: limit,
           cached_stmts: cached_stmts,
           access: access,
           counter: counter
         } = cache,
         sql,
         prepared
       ) do
    {cached_stmts, access} =
      if map_size(cached_stmts) >= limit do
        victim = find_lru_key(:maps.iterator(access), nil, nil)
        {Map.delete(cached_stmts, victim), Map.delete(access, victim)}
      else
        {cached_stmts, access}
      end

    next = counter + 1

    %{
      cache
      | cached_stmts: Map.put(cached_stmts, sql, prepared),
        access: Map.put(access, sql, next),
        counter: next,
        last_sql: sql
    }
  end

  defp touch(%__MODULE__{access: access, counter: counter} = cache, sql) do
    next = counter + 1
    %{cache | access: Map.put(access, sql, next), counter: next, last_sql: sql}
  end

  defp find_lru_key(iter, min_key, min_seq) do
    case :maps.next(iter) do
      :none ->
        min_key

      {key, seq, next_iter} ->
        if min_seq == nil or seq < min_seq do
          find_lru_key(next_iter, key, seq)
        else
          find_lru_key(next_iter, min_key, min_seq)
        end
    end
  end
end
