defmodule DataSymphony.MappingStrategiesTest do
  @moduledoc """
  Guards MAP-1 (#18): `MappingStrategies` registry.

  1. All five MVP strategies implemented as pure functions.
  2. Strategies registered under versioned names and discoverable.
  3. Unit tests cover representative inputs per strategy.
  """

  use ExUnit.Case, async: true

  alias DataSymphony.MappingStrategies

  @mvp_strategies ~w(linear string_sum string_sum_mod_scale parity_gate bucketed)

  describe "criterion 2: strategies registered under versioned names and discoverable" do
    test "names/0 lists exactly the five MVP strategies" do
      assert MappingStrategies.names() == Enum.sort(@mvp_strategies)
    end

    test "fetch/1 returns each registered strategy as an arity-3 function" do
      for name <- @mvp_strategies do
        assert {:ok, strategy} = MappingStrategies.fetch(name)
        assert is_function(strategy, 3)
      end
    end

    test "fetch/1 reports unknown names without raising" do
      assert MappingStrategies.fetch("does_not_exist") == {:error, :unknown_strategy}
    end

    test "apply/4 dispatches by name and surfaces unknown names" do
      assert MappingStrategies.apply("string_sum", "ada") ==
               {:ok, MappingStrategies.string_sum("ada", %{}, %{})}

      assert MappingStrategies.apply("nope", "ada") == {:error, :unknown_strategy}
    end
  end

  describe "criterion 1 & 3: linear" do
    test "interpolates from the column's observed span onto the output range" do
      params = %{min: 0, max: 127, data_min: 900, data_max: 1800}
      # 900 -> 0, 1800 -> 127, 1500 -> round(0 + 600 * 127 / 900) = 85
      assert MappingStrategies.linear("900", %{}, params) == 0
      assert MappingStrategies.linear("1800", %{}, params) == 127
      assert MappingStrategies.linear("1500", %{}, params) == 85
    end

    test "clamps values outside the observed span as a rounding guard" do
      params = %{min: 0, max: 127, data_min: 900, data_max: 1800}
      assert MappingStrategies.linear("500", %{}, params) == 0
      assert MappingStrategies.linear("2000", %{}, params) == 127
    end

    test "a constant column yields the range midpoint" do
      params = %{min: 0, max: 127, data_min: 50, data_max: 50}
      assert MappingStrategies.linear("50", %{}, params) == 63
    end

    test "without observed bounds, falls back to clamping the raw value" do
      assert MappingStrategies.linear("64", %{}, %{min: 0, max: 127}) == 64
      assert MappingStrategies.linear("500", %{}, %{min: 0, max: 127}) == 127
      assert MappingStrategies.linear("-5", %{}, %{min: 0, max: 127}) == 0
    end

    test "truncates floats and rejects non-numeric cells as a rest" do
      assert MappingStrategies.linear("12.9", %{}, %{min: 0, max: 127}) == 12
      assert MappingStrategies.linear("n/a", %{}, %{min: 0, max: 127}) == nil
    end
  end

  describe "criterion 1 & 3: string_sum" do
    test "sums character codes folded into the target range" do
      # ?a + ?b + ?c = 97 + 98 + 99 = 294; 0 + rem(294, 128) = 38
      assert MappingStrategies.string_sum("abc", %{}, %{min: 0, max: 127}) == 38
    end

    test "respects a non-zero minimum" do
      # rem(294, 800 - 100 + 1) = rem(294, 701) = 294; 100 + 294 = 394
      assert MappingStrategies.string_sum("abc", %{}, %{min: 100, max: 800}) == 394
    end

    test "is deterministic for the same input" do
      assert MappingStrategies.string_sum("tuesday", %{}, %{}) ==
               MappingStrategies.string_sum("tuesday", %{}, %{})
    end
  end

  describe "criterion 1 & 3: string_sum_mod_scale" do
    test "snaps the string_sum pitch onto the active scale" do
      pitch = MappingStrategies.string_sum("abc", %{}, %{min: 0, max: 127})

      snapped =
        MappingStrategies.string_sum_mod_scale("abc", %{scale: "major"}, %{min: 0, max: 127})

      major_classes = [0, 2, 4, 5, 7, 9, 11]
      assert rem(snapped, 12) in major_classes
      assert snapped <= pitch
    end

    test "different scales can yield different snapped pitches" do
      major = MappingStrategies.string_sum_mod_scale("abc", %{scale: "major"}, %{})
      pentatonic = MappingStrategies.string_sum_mod_scale("abc", %{scale: "pentatonic"}, %{})

      assert rem(pentatonic, 12) in [0, 2, 4, 7, 9]
      assert is_integer(major) and is_integer(pentatonic)
    end
  end

  describe "criterion 1 & 3: parity_gate" do
    test "maps an even character sum to on and an odd sum to off" do
      # "ab" => 97 + 98 = 195 (odd) => off
      assert MappingStrategies.parity_gate("ab", %{}, %{}) == 0
      # "abc" => 294 (even) => on
      assert MappingStrategies.parity_gate("abc", %{}, %{}) == 1
    end
  end

  describe "criterion 1 & 3: bucketed" do
    test "hashes into one of N buckets" do
      assert MappingStrategies.bucketed("abc", %{}, %{buckets: 12}) == rem(294, 12)
      assert MappingStrategies.bucketed("abc", %{}, %{buckets: 7}) == rem(294, 7)
    end

    test "defaults to 12 buckets" do
      assert MappingStrategies.bucketed("abc", %{}, %{}) in 0..11
    end
  end

  describe "criterion 1 & 3: blank cells render as rests across strategies" do
    test "nil and empty cells produce nil for every strategy" do
      for name <- @mvp_strategies, cell <- [nil, "", "   "] do
        assert {:ok, nil} = MappingStrategies.apply(name, cell, %{scale: "major"}, %{})
      end
    end
  end
end
