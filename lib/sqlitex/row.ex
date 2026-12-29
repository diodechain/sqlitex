defmodule Sqlitex.Row do
  @moduledoc false

  def from(_types, _columns, [], _into), do: []

  def from(_types, _columns, rows, :raw_list) do
    for row <- rows, do: Tuple.to_list(row)
  end

  def from(types, columns, rows, into) do
    from_compiled(compile_types(types), columns, rows, into)
  end

  @compile {:inline, undef: 1}

  def from_compiled(_compiled_types, _columns, [], _into), do: []

  def from_compiled(_compiled_types, _columns, rows, :raw_list) do
    for row <- rows, do: Tuple.to_list(row)
  end

  def from_compiled(compiled_types, columns, rows, into) do
    from_spec(compile_spec(compiled_types, columns), rows, into)
  end

  def compile_spec(compiled_types, columns) do
    if all_passthrough?(compiled_types) do
      case columns do
        [c1] -> {:passthrough_1, c1}
        [c1, c2] -> {:passthrough_2, c1, c2}
        [c1, c2, c3] -> {:passthrough_3, c1, c2, c3}
        _ -> {:passthrough, :lists.reverse(columns)}
      end
    else
      {:typed, :lists.reverse(columns), :lists.reverse(compiled_types)}
    end
  end

  def from_spec(_spec, [], _into), do: []

  def from_spec(_spec, rows, :raw_list) do
    for row <- rows, do: Tuple.to_list(row)
  end

  def from_spec({:passthrough_1, c1}, rows, []) do
    for {v1} <- rows, do: [{c1, undef(v1)}]
  end

  def from_spec({:passthrough_1, c1}, rows, %{} = into) when map_size(into) == 0 do
    for {v1} <- rows, do: %{c1 => undef(v1)}
  end

  def from_spec({:passthrough_1, c1}, rows, into) do
    for {v1} <- rows, do: Enum.into([{c1, undef(v1)}], into)
  end

  def from_spec({:passthrough_2, c1, c2}, rows, []) do
    for {v1, v2} <- rows, do: [{c1, undef(v1)}, {c2, undef(v2)}]
  end

  def from_spec({:passthrough_2, c1, c2}, rows, %{} = into) when map_size(into) == 0 do
    for {v1, v2} <- rows, do: %{c1 => undef(v1), c2 => undef(v2)}
  end

  def from_spec({:passthrough_2, c1, c2}, rows, into) do
    for {v1, v2} <- rows, do: Enum.into([{c1, undef(v1)}, {c2, undef(v2)}], into)
  end

  def from_spec({:passthrough_3, c1, c2, c3}, rows, []) do
    for {v1, v2, v3} <- rows, do: [{c1, undef(v1)}, {c2, undef(v2)}, {c3, undef(v3)}]
  end

  def from_spec({:passthrough_3, c1, c2, c3}, rows, %{} = into) when map_size(into) == 0 do
    for {v1, v2, v3} <- rows, do: %{c1 => undef(v1), c2 => undef(v2), c3 => undef(v3)}
  end

  def from_spec({:passthrough_3, c1, c2, c3}, rows, into) do
    for {v1, v2, v3} <- rows,
        do: Enum.into([{c1, undef(v1)}, {c2, undef(v2)}, {c3, undef(v3)}], into)
  end

  def from_spec({:passthrough, rev_cols}, rows, []) do
    for row <- rows, do: build_kw_passthrough(rev_cols, row, tuple_size(row) - 1, [])
  end

  def from_spec({:passthrough, rev_cols}, rows, %{} = into) when map_size(into) == 0 do
    for row <- rows,
        do: :maps.from_list(build_kw_passthrough(rev_cols, row, tuple_size(row) - 1, []))
  end

  def from_spec({:passthrough, rev_cols}, rows, into) do
    for row <- rows,
        do: Enum.into(build_kw_passthrough(rev_cols, row, tuple_size(row) - 1, []), into)
  end

  def from_spec({:typed, rev_cols, rev_types}, rows, []) do
    for row <- rows,
        do: build_kw_typed(rev_cols, rev_types, row, tuple_size(row) - 1, [])
  end

  def from_spec({:typed, rev_cols, rev_types}, rows, %{} = into) when map_size(into) == 0 do
    for row <- rows,
        do: :maps.from_list(build_kw_typed(rev_cols, rev_types, row, tuple_size(row) - 1, []))
  end

  def from_spec({:typed, rev_cols, rev_types}, rows, into) do
    for row <- rows,
        do:
          Enum.into(
            build_kw_typed(rev_cols, rev_types, row, tuple_size(row) - 1, []),
            into
          )
  end

  defp undef(:undefined), do: nil
  defp undef(val), do: val

  def compile_types(types) do
    Enum.map(types, &compile_type/1)
  end

  defp compile_type(nil), do: :passthrough

  defp compile_type(type) when is_atom(type) do
    type |> Atom.to_string() |> String.downcase() |> compile_type_string()
  end

  defp compile_type(type) when is_binary(type) do
    type |> String.downcase() |> compile_type_string()
  end

  defp compile_type(_type), do: :passthrough

  defp compile_type_string("boolean"), do: :boolean
  defp compile_type_string("date"), do: :date
  defp compile_type_string("time"), do: :time
  defp compile_type_string("datetime"), do: :datetime
  defp compile_type_string("decimal"), do: :decimal

  defp compile_type_string("decimal(" <> rest) do
    [precision, scale] =
      rest
      |> String.trim_trailing(")")
      |> String.split(",")
      |> Enum.map(&(&1 |> String.trim() |> String.to_integer()))

    {:decimal, precision, scale}
  end

  defp compile_type_string(_), do: :passthrough

  defp all_passthrough?([]), do: true
  defp all_passthrough?([:passthrough | rest]), do: all_passthrough?(rest)
  defp all_passthrough?(_), do: false

  defp build_kw_passthrough([], _row, _idx, acc), do: acc

  defp build_kw_passthrough([col | cols], row, idx, acc) do
    val =
      case elem(row, idx) do
        :undefined -> nil
        v -> v
      end

    build_kw_passthrough(cols, row, idx - 1, [{col, val} | acc])
  end

  defp build_kw_typed([], _types, _row, _idx, acc), do: acc

  defp build_kw_typed([col | cols], [type | types], row, idx, acc) do
    val = translate_value(elem(row, idx), type)
    build_kw_typed(cols, types, row, idx - 1, [{col, val} | acc])
  end

  ## Convert SQLite values/types to Elixir types

  defp translate_value(:undefined, _type), do: nil
  defp translate_value(val, :passthrough), do: val

  # date is empty ""
  defp translate_value("", :date), do: nil
  defp translate_value(date, :date) when is_binary(date), do: to_date(date)

  # time is empty ""
  defp translate_value("", :time), do: nil
  defp translate_value(time, :time) when is_binary(time), do: to_time(time)

  # datetime is empty ""
  defp translate_value("", :datetime), do: nil

  # datetime format is "YYYY-MM-DD HH:MM:SS.FFFFFF" or "YYYY-MM-DD"
  defp translate_value(datetime, :datetime) when is_binary(datetime) do
    case String.split(datetime) do
      [date, time] -> {to_date(date), to_time(time)}
      [date] -> to_date(date)
    end
  end

  defp translate_value(0, :boolean), do: false
  defp translate_value(1, :boolean), do: true

  defp translate_value(int, :decimal) when is_integer(int) do
    Decimal.new(int)
  end

  defp translate_value(float, :decimal) when is_float(float) do
    Decimal.from_float(float)
  end

  defp translate_value(int, {:decimal, precision, scale}) when is_integer(int) do
    {result, _} = int |> Integer.to_string() |> Float.parse()
    translate_value(result, {:decimal, precision, scale})
  end

  defp translate_value(float, {:decimal, precision, scale}) when is_float(float) do
    Decimal.Context.with(%Decimal.Context{precision: precision, rounding: :down}, fn ->
      float |> Float.round(scale) |> Decimal.from_float() |> Decimal.apply_context()
    end)
  end

  defp translate_value(val, _type), do: val

  defp to_date(date) do
    <<yr::binary-size(4), "-", mo::binary-size(2), "-", da::binary-size(2)>> = date
    {String.to_integer(yr), String.to_integer(mo), String.to_integer(da)}
  end

  defp to_time(<<hr::binary-size(2), ":", mi::binary-size(2)>>) do
    {String.to_integer(hr), String.to_integer(mi), 0, 0}
  end

  defp to_time(<<hr::binary-size(2), ":", mi::binary-size(2), ":", se::binary-size(2)>>) do
    {String.to_integer(hr), String.to_integer(mi), String.to_integer(se), 0}
  end

  defp to_time(
         <<hr::binary-size(2), ":", mi::binary-size(2), ":", se::binary-size(2), ".", fr::binary>>
       ) do
    len = byte_size(fr)

    us =
      cond do
        len == 6 -> String.to_integer(fr)
        len < 6 -> String.to_integer(fr <> String.duplicate("0", 6 - len))
        true -> String.to_integer(binary_part(fr, 0, 6))
      end

    {String.to_integer(hr), String.to_integer(mi), String.to_integer(se), us}
  end
end
