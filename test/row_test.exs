defmodule Sqlitex.RowTest do
  use ExUnit.Case
  import Sqlitex.Row

  test "supports the YYYY-MM-DD HH:MM format" do
    [row] = from([:datetime], [:test], [{"1988-02-14 15:17"}], %{})
    assert %{test: {{1988, 2, 14}, {15, 17, 0, 0}}} == row
  end

  test "supports the YYYY-MM-DD HH:MM:SS format" do
    [row] = from([:datetime], [:test], [{"1988-02-14 15:17:11"}], %{})
    assert %{test: {{1988, 2, 14}, {15, 17, 11, 0}}} == row
  end

  test "supports the YYYY-MM-DD HH:MM:SS.FFF format" do
    [row] = from([:datetime], [:test], [{"1988-02-14 15:17:11.123"}], %{})
    assert %{test: {{1988, 2, 14}, {15, 17, 11, 123_000}}} == row
  end

  test "supports the YYYY-MM-DD HH:MM:SS.FFFFFF format" do
    [row] = from([:datetime], [:test], [{"1988-02-14 15:17:11.123456"}], %{})
    assert %{test: {{1988, 2, 14}, {15, 17, 11, 123_456}}} == row
  end

  test "truncates fractional seconds longer than 6 digits" do
    [row] = from([:datetime], [:test], [{"1988-02-14 15:17:11.123456789"}], %{})
    assert %{test: {{1988, 2, 14}, {15, 17, 11, 123_456}}} == row
  end

  test "parses decimal types (int, float, negative, zero, unscaled)" do
    [row] = from([:"DECIMAL(2,1)"], [:cost], [{1}], [])
    value = Decimal.new(1, 10, -1)
    assert [{:cost, value}] == row

    [neg] = from([:"DECIMAL(4,2)"], [:cost], [{-12.345}], [])
    assert Decimal.equal?(neg[:cost], Decimal.new("-12.35"))

    [zero] = from([:"DECIMAL(4,2)"], [:cost], [{0}], [])
    assert Decimal.equal?(zero[:cost], Decimal.new("0"))

    [int_unscaled] = from([:DECIMAL], [:cost], [{42}], [])
    assert int_unscaled == [cost: Decimal.new(42)]

    [flt_unscaled] = from([:DECIMAL], [:cost], [{1.25}], [])
    assert Decimal.equal?(flt_unscaled[:cost], Decimal.new("1.25"))
  end

  test "handles empty rows, :undefined -> nil, :raw_list, and custom Collectable" do
    assert from([:INTEGER, :"DECIMAL(10,2)"], [:a, :b], [], []) == []
    assert from_compiled(compile_types([:INTEGER]), [:a], [], %{}) == []

    assert from([:INTEGER, :TEXT], [:a, :b], [{:undefined, "x"}], []) == [[a: nil, b: "x"]]
    assert from([:INTEGER, :TEXT], [:a, :b], [{1, :undefined}], %{}) == [%{a: 1, b: nil}]
    assert from([:INTEGER, :TEXT], [:a, :b], [{1, "x"}], :raw_list) == [[1, "x"]]

    [set] = from([:INTEGER, :TEXT], [:a, :b], [{1, "x"}], MapSet.new())
    assert set == MapSet.new([{:a, 1}, {:b, "x"}])

    [typed_set] = from([:BOOLEAN, :INTEGER], [:ok, :n], [{1, 5}], MapSet.new())
    assert typed_set == MapSet.new([{:ok, true}, {:n, 5}])
  end
end
