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

  test "compile_spec and from_spec cover 1, 2, 3, 4+ passthrough and typed columns across destinations" do
    # 1 passthrough column
    spec1 = compile_spec(compile_types([:INTEGER]), [:a])
    assert spec1 == {:passthrough_1, :a}
    assert from_spec(spec1, [{1}, {:undefined}], []) == [[a: 1], [a: nil]]
    assert from_spec(spec1, [{1}, {:undefined}], %{}) == [%{a: 1}, %{a: nil}]
    assert from_spec(spec1, [{1}], %{existing: true}) == [%{existing: true, a: 1}]
    assert from_spec(spec1, [{1}], MapSet.new()) == [MapSet.new([{:a, 1}])]
    assert from_spec(spec1, [{1}], :raw_list) == [[1]]
    assert from_spec(spec1, [], []) == []

    # 2 passthrough columns
    spec2 = compile_spec(compile_types([:INTEGER, :TEXT]), [:a, :b])
    assert spec2 == {:passthrough_2, :a, :b}
    assert from_spec(spec2, [{1, :undefined}], []) == [[a: 1, b: nil]]
    assert from_spec(spec2, [{1, "x"}], %{}) == [%{a: 1, b: "x"}]
    assert from_spec(spec2, [{1, "x"}], %{seed: 0}) == [%{seed: 0, a: 1, b: "x"}]
    assert from_spec(spec2, [{1, "x"}], MapSet.new()) == [MapSet.new([{:a, 1}, {:b, "x"}])]
    assert from_spec(spec2, [{1, "x"}], :raw_list) == [[1, "x"]]

    # 3 passthrough columns
    spec3 = compile_spec(compile_types([:BLOB, :BLOB, :INTEGER]), [:p, :h, :n])
    assert spec3 == {:passthrough_3, :p, :h, :n}
    assert from_spec(spec3, [{"p", :undefined, 7}], []) == [[p: "p", h: nil, n: 7]]
    assert from_spec(spec3, [{"p", "h", 7}], %{}) == [%{p: "p", h: "h", n: 7}]
    assert from_spec(spec3, [{"p", "h", 7}], %{s: 1}) == [%{s: 1, p: "p", h: "h", n: 7}]

    assert from_spec(spec3, [{"p", "h", 7}], MapSet.new()) == [
             MapSet.new([{:p, "p"}, {:h, "h"}, {:n, 7}])
           ]

    # 4+ passthrough columns
    spec4 = compile_spec(compile_types([:INTEGER, :TEXT, :BLOB, :INTEGER]), [:a, :b, :c, :d])
    assert spec4 == {:passthrough, [:d, :c, :b, :a]}
    assert from_spec(spec4, [{1, "b", :undefined, 4}], []) == [[a: 1, b: "b", c: nil, d: 4]]
    assert from_spec(spec4, [{1, "b", "c", 4}], %{}) == [%{a: 1, b: "b", c: "c", d: 4}]

    assert from_spec(spec4, [{1, "b", "c", 4}], %{z: 9}) == [
             %{z: 9, a: 1, b: "b", c: "c", d: 4}
           ]

    # Typed columns
    spec_typed = compile_spec(compile_types([:BOOLEAN, :INTEGER]), [:flag, :n])
    assert spec_typed == {:typed, [:n, :flag], [:passthrough, :boolean]}
    assert from_spec(spec_typed, [{1, :undefined}], []) == [[flag: true, n: nil]]
    assert from_spec(spec_typed, [{0, 3}], %{}) == [%{flag: false, n: 3}]
    assert from_spec(spec_typed, [{1, 3}], %{seed: 1}) == [%{seed: 1, flag: true, n: 3}]
    assert from_spec(spec_typed, [{1, 3}], MapSet.new()) == [MapSet.new([{:flag, true}, {:n, 3}])]
    assert from_spec(spec_typed, [{1, 3}], :raw_list) == [[1, 3]]

    # Duplicate column names preserve keyword order and last-wins map behavior
    spec_dup = compile_spec(compile_types([:INTEGER, :INTEGER]), [:x, :x])
    assert from_spec(spec_dup, [{1, 2}], []) == [[x: 1, x: 2]]
    assert from_spec(spec_dup, [{1, 2}], %{}) == [%{x: 2}]
  end
end
