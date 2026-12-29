defmodule Sqlitex.Config do
  @moduledoc false

  @default_call_timeout 5_000
  @default_db_timeout 5_000
  @default_db_chunk_size 5_000

  def call_timeout(opts \\ []) do
    case :lists.keyfind(:call_timeout, 1, opts) do
      {:call_timeout, val} ->
        val

      false ->
        case :lists.keyfind(:timeout, 1, opts) do
          {:timeout, val} ->
            val

          false ->
            Application.get_env(:sqlitex, :call_timeout, @default_call_timeout)
        end
    end
  end

  def db_timeout(opts \\ []) do
    case :lists.keyfind(:db_timeout, 1, opts) do
      {:db_timeout, val} ->
        val

      false ->
        Application.get_env(:sqlitex, :db_timeout, @default_db_timeout)
    end
  end

  def db_chunk_size(opts \\ []) do
    case :lists.keyfind(:db_chunk_size, 1, opts) do
      {:db_chunk_size, val} ->
        val

      false ->
        Application.get_env(:sqlitex, :db_chunk_size, @default_db_chunk_size)
    end
  end
end
